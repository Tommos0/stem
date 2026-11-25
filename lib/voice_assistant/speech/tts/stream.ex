defmodule VoiceAssistant.Speech.TTS.Stream do
  @moduledoc """
  The stage synthesis is (PROV-2, PROV-5, PROV-9).

  Text arrives clause by clause as the pipeline cuts it, and each clause is one
  request to the vendor: `say/2` queues a clause, and the stream asks for them
  one at a time and in the order they were given, so a clause is never spoken
  out of turn and two requests are never in flight at once. What the vendor
  answered is then emitted in frames of `:chunk_ms` — the framing the socket
  writes (XPORT-2, XPORT-3) — and `{:spoken, text}` ends the clause.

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
      # The clause being spoken, and the audio of it still to emit.
      text: nil,
      audio: <<>>,
      closed?: false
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

  # Closing takes no more clauses, and lets the ones already taken finish.
  def handle_cast(:close, state), do: next(%{state | closed?: true})

  def handle_cast(:stop, state), do: {:stop, :normal, abandon(state)}

  @impl true
  def handle_info({:reply, ref, result}, %{request: %{ref: ref}} = state) do
    state = clear_request(state)

    case result do
      {:ok, pcm} when is_binary(pcm) -> next(spoken(state, pcm))
      {:ok, other} -> next(failed(state, {:unexpected, other}))
      {:error, reason} -> next(failed(state, reason))
    end
  end

  def handle_info({:timeout, ref}, %{request: %{ref: ref} = request} = state) do
    Logger.warning("text to speech: the request for #{inspect(request.text)} did not answer")
    next(failed(clear_request(state), :timeout))
  end

  # One frame of the clause being spoken, and the next one behind it: the audio
  # leaves a frame at a time so that a `:stop` already in the mailbox is handled
  # before the frame after it. That is what makes a cancelled reply go quiet
  # mid-clause instead of at the end of one (PIPE-6, LAT-2).
  def handle_info(:chunk, %{text: text} = state) when is_binary(text) do
    bytes = Audio.frame_bytes(sample_rate(state), Keyword.get(state.settings, :chunk_ms, 20))

    case state.audio do
      <<frame::binary-size(bytes), rest::binary>> ->
        send(state.owner, {state.tag, {:audio, frame}})
        {:noreply, %{state | audio: rest} |> chunk()}

      # The last frame is whatever is left of the clause, however short, and the
      # clause is spoken.
      audio ->
        if audio != <<>>, do: send(state.owner, {state.tag, {:audio, audio}})
        send(state.owner, {state.tag, {:spoken, text}})
        next(%{state | text: nil, audio: <<>>})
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

    {:ok, pid} =
      Task.start(fn -> send(owner, {:reply, ref, synthesize(provider, text, settings)}) end)

    timeout = Keyword.get(settings, :timeout_ms, 10_000)

    request = %{
      ref: ref,
      pid: pid,
      text: text,
      timer: Process.send_after(self(), {:timeout, ref}, timeout)
    }

    {:noreply, %{state | request: request, text: text}}
  end

  # A provider that raises is a stage that failed, not a call that crashed
  # (PROV-9).
  defp synthesize(provider, text, settings) do
    provider.synthesize(text, settings)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  ## what the vendor answered

  # The clause is spoken: its audio is emitted in frames, and the last of them
  # is followed by `{:spoken, text}`. A clause the vendor answered with no audio
  # at all is spoken too, and there is simply nothing to hear.
  defp spoken(state, <<>>) do
    send(state.owner, {state.tag, {:spoken, state.text}})
    %{state | text: nil}
  end

  defp spoken(state, pcm), do: %{state | audio: pcm} |> chunk()

  # A clause that could not be spoken is an event, and the stage carries on:
  # whether the utterance ends is the pipeline's decision (PIPE-7, PROV-9).
  defp failed(state, reason) do
    send(state.owner, {state.tag, {:error, {:tts, reason}}})
    %{state | text: nil, audio: <<>>}
  end

  defp chunk(state) do
    send(self(), :chunk)
    state
  end

  defp abandon(%{request: nil} = state) do
    %{state | queue: :queue.new(), text: nil, audio: <<>>}
  end

  defp abandon(%{request: request} = state) do
    Process.cancel_timer(request.timer)
    if Process.alive?(request.pid), do: Process.exit(request.pid, :kill)
    abandon(%{state | request: nil})
  end

  defp clear_request(%{request: request} = state) do
    Process.cancel_timer(request.timer)
    %{state | request: nil}
  end

  # The rate the transport writes (XPORT-3), which is the rate a provider
  # answers at: it is the provider that resamples what its vendor said.
  defp sample_rate(state), do: Keyword.get(state.settings, :sample_rate, 16_000)
end
