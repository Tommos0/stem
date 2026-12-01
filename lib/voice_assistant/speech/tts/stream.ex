defmodule VoiceAssistant.Speech.TTS.Stream do
  @moduledoc """
  The stage synthesis is (PROV-2, PROV-5, PROV-9, PROV-12).

  Text arrives clause by clause as the pipeline cuts it, and each clause is one
  request to the vendor: `say/2` queues a clause, and the stream asks for them
  one at a time and in the order they were given, so a clause is never spoken
  out of turn and two requests are never in flight at once. What the vendor
  answers is framed as it writes it — frames of `:chunk_ms`, the framing the
  socket writes (XPORT-2, XPORT-3) — so a clause leaves the stage as its audio
  arrives and not once the vendor has finished it (PROV-12), and
  `{:spoken, text}` ends the clause.

  Every way a vendor can go wrong is an event and not an exception: a request
  that fails, a payload that is not audio, a provider that raises and a request
  that never answers all arrive as `{:error, reason}`, and the call carries on
  (PROV-9, PIPE-7). Closing or stopping the stream abandons the request in
  flight, so a cancelled reply stops costing money where it is (PIPE-6).
  """

  use GenServer

  require Logger

  alias VoiceAssistant.Audio

  @type t :: pid()

  @doc """
  Starts a synthesis stage for `provider`, sending `{tag, event}` to `owner`.

  `settings` are the stage's settings (PROV-6) and carry the key the provider
  authorises its requests with.
  """
  @spec start_link(module(), pid(), term(), keyword()) :: {:ok, t()} | {:error, term()}
  def start_link(provider, owner, tag, settings) do
    GenServer.start_link(__MODULE__, {provider, owner, tag, settings})
  end

  @doc "Gives the stage a clause of the reply to speak (PROV-2, PROV-5)."
  @spec say(t(), String.t()) :: :ok
  def say(stream, text) when is_binary(text), do: GenServer.cast(stream, {:say, text})

  @doc "Ends the stream once the clauses already given are spoken (PROV-2)."
  @spec close(t()) :: :ok
  def close(stream), do: GenServer.cast(stream, :close)

  @doc "Stops the stream, abandoning the clause in flight (PIPE-6)."
  @spec stop(t()) :: :ok
  def stop(stream), do: GenServer.cast(stream, :stop)

  @doc """
  Points the stage at another provider, model or voice (VOICE-2).

  The clause in flight is the one before the switch: it is not asked for again,
  and it finishes with the provider it was asked of. The next clause taken from
  the queue is asked of this one, with these settings.
  """
  @spec set_voice(t(), module(), keyword()) :: :ok
  def set_voice(stream, provider, settings),
    do: GenServer.cast(stream, {:voice, provider, settings})

  ## server

  @impl true
  def init({provider, owner, tag, settings}) do
    state = %{
      provider: provider,
      owner: owner,
      tag: tag,
      settings: settings,
      # The clauses given and not yet asked for, in the order they were given.
      queue: :queue.new(),
      # The one request in flight, if there is one.
      request: nil,
      # The clause being spoken, the audio of it not yet framed, and whether the
      # vendor has written all of it.
      text: nil,
      audio: <<>>,
      finished?: false,
      closed?: false,
      # The framing is the transport's own and does not change with the voice, so
      # it is taken once, from the settings the stage was opened with: a clause
      # in flight keeps the framing it started with (XPORT-2).
      frame_bytes:
        Audio.frame_bytes(
          Keyword.get(settings, :sample_rate, 16_000),
          Keyword.get(settings, :chunk_ms, 20)
        )
    }

    {:ok, state}
  end

  # A clause joins the queue, and `next/1` starts it when the stage is free:
  # that queue and this one line are the whole of the ordering — one request in
  # flight, in the order the clauses were given.
  @impl true
  def handle_cast({:say, text}, %{closed?: false} = state) do
    next(%{state | queue: :queue.in(text, state.queue)})
  end

  # A clause given after the reply is over is not one to speak.
  def handle_cast({:say, _text}, state), do: {:noreply, state}

  # VOICE-2: the clauses after this one are asked of the provider the call was
  # switched to. The one in flight is the one before the switch, so nothing of it
  # is asked for again, and the framing it started with stays the stage's own.
  def handle_cast({:voice, provider, settings}, state),
    do: {:noreply, %{state | provider: provider, settings: settings}}

  # Closing takes no more clauses, and lets the ones already taken finish.
  def handle_cast(:close, state), do: next(%{state | closed?: true})

  def handle_cast(:stop, state), do: {:stop, :normal, abandon(state)}

  # A stretch of the clause being spoken, as the vendor writes it (PROV-12): it
  # joins the audio not yet framed, and the frames it completes leave one at a
  # time.
  @impl true
  def handle_info({:tts_audio, ref, pcm}, %{request: %{ref: ref}, text: text} = state)
      when is_binary(text) and is_binary(pcm) do
    {:noreply, %{state | audio: state.audio <> pcm} |> chunk()}
  end

  # A stretch of a clause the stage abandoned: there is nothing to speak it in.
  def handle_info({:tts_audio, _ref, _pcm}, state), do: {:noreply, state}

  def handle_info({:reply, ref, result}, %{request: %{ref: ref}} = state) do
    state = drop_request(state)

    case result do
      {:ok, :spoken} -> next(finish(state))
      {:ok, other} -> next(failed(state, {:unexpected, other}))
      {:error, reason} -> next(failed(state, reason))
    end
  end

  def handle_info({:timeout, ref}, %{request: %{ref: ref} = request} = state) do
    Logger.warning("text to speech: the request for #{inspect(request.text)} did not answer")
    next(failed(drop_request(state), :timeout))
  end

  # One frame of the clause being spoken, and the next one behind it: the audio
  # leaves a frame at a time so that a `:stop` already in the mailbox is handled
  # before the frame after it. That is what makes a cancelled reply go quiet
  # mid-clause instead of at the end of one (PIPE-6, LAT-2).
  def handle_info(:chunk, %{text: text} = state) when is_binary(text) do
    case state.audio do
      <<frame::binary-size(state.frame_bytes), rest::binary>> ->
        send(state.owner, {state.tag, {:audio, frame}})
        {:noreply, %{state | audio: rest} |> chunk()}

      # The vendor has written all of this clause, so what is left over is its
      # last frame, however short (XPORT-2), and the clause is spoken once it
      # has gone.
      _short when state.finished? ->
        next(spoken(state))

      # Not a frame yet, and the clause is still being written: it waits for the
      # rest of it (PROV-12).
      _short ->
        {:noreply, state}
    end
  end

  # A reply to a request the stream abandoned, or a frame tick after it stopped:
  # nothing to do, and nothing to read later.
  def handle_info(_late, state), do: {:noreply, state}

  ## the vendor's request, in flight

  # The stage is free when nothing is in flight and no clause is being spoken,
  # and then the next clause given is asked for.
  defp next(%{request: nil, text: nil} = state) do
    case :queue.out(state.queue) do
      {{:value, text}, queue} ->
        ask(%{state | queue: queue}, text)

      {:empty, _queue} ->
        # The reply is over and there is nothing left to say: the stage is done.
        if state.closed?, do: {:stop, :normal, state}, else: {:noreply, state}
    end
  end

  defp next(state), do: {:noreply, state}

  defp ask(state, text) do
    ref = make_ref()
    provider = state.provider
    settings = state.settings
    owner = self()

    # What the vendor writes goes to the stage as it arrives (PROV-12), from the
    # process that is reading the vendor's answer — so the audio of a clause is
    # ordered before the result that ends it, and stopping the stage stops that
    # reading.
    sink = fn pcm -> send(owner, {:tts_audio, ref, pcm}) end

    {:ok, pid} =
      Task.start(fn ->
        send(owner, {:reply, ref, synthesize(provider, text, settings, sink)})
      end)

    timeout = Keyword.get(settings, :timeout_ms, 10_000)

    request = %{
      ref: ref,
      pid: pid,
      text: text,
      timer: Process.send_after(self(), {:timeout, ref}, timeout)
    }

    {:noreply, %{state | request: request, text: text, finished?: false}}
  end

  # A provider that raises is a stage that failed, not a call that crashed
  # (PROV-9).
  defp synthesize(provider, text, settings, sink) do
    provider.synthesize(text, settings, sink)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  ## what the vendor answered

  # The vendor's answer for the clause is over: what is still unframed is the
  # last frame of it, however short, and the frames before it leave first. The
  # frame ticks the stage had already queued carry it out, so the last frame is
  # a frame and not the whole of what had arrived (XPORT-2).
  defp finish(%{text: nil} = state), do: state
  defp finish(state), do: %{state | finished?: true} |> chunk()

  # The clause is spoken: what is left of its audio has been emitted, and
  # `{:spoken, text}` ends it. A clause whose vendor answered with no audio at
  # all is spoken too, and there is simply nothing to hear.
  defp spoken(state) do
    if state.audio != <<>>, do: send(state.owner, {state.tag, {:audio, state.audio}})
    send(state.owner, {state.tag, {:spoken, state.text}})
    %{state | text: nil, audio: <<>>, finished?: false}
  end

  # A clause that could not be spoken is an event, and the stage carries on:
  # whether the utterance ends is the pipeline's decision (PIPE-7, PROV-9).
  defp failed(state, reason) do
    send(state.owner, {state.tag, {:error, {:tts, reason}}})
    %{state | text: nil, audio: <<>>, finished?: false}
  end

  defp chunk(state) do
    send(self(), :chunk)
    state
  end

  defp abandon(state) do
    state = drop_request(state)
    %{state | queue: :queue.new(), audio: <<>>, finished?: false}
  end

  # The request in flight is dropped: the task reading the vendor's answer is
  # killed rather than left to read it — a killed reader closes the connection
  # it was reading (PIPE-6) — and the stage goes on with the next clause.
  defp drop_request(%{request: nil} = state), do: state

  defp drop_request(%{request: request} = state) do
    Process.cancel_timer(request.timer)

    if Process.alive?(request.pid) do
      Process.unlink(request.pid)
      Process.exit(request.pid, :kill)
    end

    %{state | request: nil}
  end
end
