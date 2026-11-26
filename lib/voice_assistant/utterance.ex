defmodule VoiceAssistant.Utterance do
  @moduledoc """
  One utterance's reply: the model's stream, the clauses it is cut into, and
  the audio synthesis produces (PIPE-2, PIPE-3, PIPE-4, PIPE-6).

  A call starts one when the user stops speaking and hands it the turn's final
  transcript when the stage yields it. Everything the reply needs is a child of
  this process — the model's stream and synthesis's stream — and this process
  owns the audio it hands the socket. A barge-in, which terminates it, therefore
  closes both streams and stops the audio with it, rather than leaving a stage
  open to be read later (PIPE-6).

  The frames go to the socket at the rate a speaker plays them — one per frame
  interval, the stage having framed them already — so the call is `:speaking`
  for as long as the audio lasts, which is what a barge-in stopping it and the
  page's own playback both depend on (TURN-4, LAT-2). The first frame of a
  clause is written the moment it arrives, so pacing never delays the reply's
  first audio (LAT-1), and the clauses behind it are written while the model is
  still writing the rest of the reply (PIPE-4).
  """

  use GenServer, restart: :temporary

  alias VoiceAssistant.{Chat.LLM, Pipeline, Speech.TTS}

  @doc """
  Starts an utterance under `supervisor`, answering with its pid and the
  reference the call knows the turn by.

  Options: `:call` (the pid to report to), `:transcript` (the final transcript,
  when it is already in hand), `:stages` (the stages the call runs — this
  process runs the `:llm` and `:tts` of them), `:llm` and `:tts` (each stage's
  settings, provider included), :voice` (the call's voice settings), `:say` (a line to speak with no model in
  it) and `:frame_ms` (the frame interval the audio is written at).
  """
  @spec start(Supervisor.supervisor(), keyword()) :: {:ok, pid(), reference()} | {:error, term()}
  def start(supervisor, opts) do
    ref = make_ref()

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, Keyword.put(opts, :ref, ref)}) do
      {:ok, pid} -> {:ok, pid, ref}
      other -> other
    end
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc """
  Hands the utterance its turn's final transcript, which is what starts the
  reply (PIPE-3, PIPE-9). A partial hypothesis is never handed over.
  """
  def ask(utterance, transcript), do: GenServer.cast(utterance, {:transcript, transcript})

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    ref = Keyword.fetch!(opts, :ref)

    state = %{
      ref: ref,
      llm_tag: {ref, :llm},
      tts_tag: {ref, :tts},
      call: Keyword.fetch!(opts, :call),
      stages: Keyword.get(opts, :stages, [:llm, :tts]),
      transcript: Keyword.get(opts, :transcript),
      say: Keyword.get(opts, :say),
      voice: Keyword.get(opts, :voice, []),
      llm_settings: Keyword.get(opts, :llm, []),
      tts_settings: Keyword.get(opts, :tts, []),
      frame_ms: Keyword.get(opts, :frame_ms, 20),
      llm: nil,
      tts: nil,
      failure: nil,
      text: "",
      spoken: "",
      tail: "",
      clauses: :queue.new(),
      speaking?: false,
      llm_done?: false,
      closed?: false,
      finished?: false,
      llm_at: nil,
      tts_at: nil,
      frames: :queue.new(),
      bytes: 0,
      playing?: false,
      next_at: nil
    }

    {:ok, state, {:continue, :reply}}
  end

  @impl true
  def handle_continue(:reply, state) do
    if state.say != nil or state.transcript != nil do
      reply(state, if(state.say != nil, do: :say, else: :reply))
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_cast({:transcript, _transcript}, %{say: say} = state) when say != nil,
    do: {:noreply, state}

  def handle_cast({:transcript, transcript}, state),
    do: reply(%{state | transcript: transcript}, :reply)

  ## the reply

  defp reply(state, mode) do
    state = open_tts(state)

    state =
      cond do
        state.failure != nil ->
          fail(state, state.failure)

        mode == :say ->
          state |> Map.put(:llm_done?, true) |> clause(state.say)

        :llm in state.stages ->
          open_model(state)

        true ->
          # A call whose reply has no model in it says the transcript itself
          # (PIPE-3).
          state |> Map.put(:llm_done?, true) |> clause(state.transcript)
      end

    reply_return(state)
  end

  # Synthesis is opened first, so that a model which never opens still has a
  # voice to say so with (PIPE-7).
  defp open_tts(%{tts: tts} = state) when tts != nil, do: state

  defp open_tts(state) do
    if :tts in state.stages do
      case TTS.open(state.tts_settings[:provider], self(), state.tts_tag, state.tts_settings) do
        {:ok, tts} -> %{state | tts: tts}
        {:error, message} -> %{state | failure: {:tts, message}}
      end
    else
      state
    end
  end

  defp open_model(state) do
    messages = Pipeline.messages(state.transcript, state.voice)

    case LLM.open(
           state.llm_settings[:provider],
           self(),
           state.llm_tag,
           messages,
           state.llm_settings
         ) do
      {:ok, llm} -> state |> Map.put(:llm, llm) |> Map.put(:llm_at, now())
      {:error, message} -> fail(%{state | llm: nil}, {:llm, message})
    end
  end

  ## the model's stream

  @impl true
  def handle_info({tag, event}, %{llm_tag: tag} = state) do
    state =
      case event do
        {:delta, text} -> delta(state, text)
        {:tool_call, call} -> tool_call(state, call)
        {:done, reason} -> model_done(state, reason)
        {:error, reason} -> fail(state, reason)
        _other -> state
      end

    reply_return(state)
  end

  # Synthesis, one clause at a time (PIPE-3, PIPE-4). A frame is written as it
  # arrives — it is already framed for the transport — and written at the rate
  # it plays, so a barge-in stops the reply where it is (LAT-2).
  def handle_info({tag, event}, %{tts_tag: tag} = state) do
    state =
      case event do
        {:audio, frame} -> enqueue(state, frame)
        {:spoken, text} -> spoken(state, text)
        {:error, reason} -> fail(state, reason)
        _other -> state
      end

    reply_return(state)
  end

  def handle_info(:next_frame, state), do: reply_return(pump(state))

  def handle_info({:EXIT, _pid, _reason}, state), do: reply_return(state)
  def handle_info(_other, state), do: reply_return(state)

  @impl true
  def terminate(_reason, state) do
    # PIPE-6: a cancelled turn closes every stage it opened. Each stream is
    # unlinked first, so it stops itself and runs its own cleanup — killing the
    # request in flight — rather than losing that race to this process's exit.
    stop_stream(state.llm, &LLM.stop/1)
    stop_stream(state.tts, &TTS.stop/1)
    :ok
  end

  defp stop_stream(nil, _stop), do: :ok

  defp stop_stream(stream, stop) do
    Process.unlink(stream)
    stop.(stream)
  catch
    # A stage that has already ended has nothing left to close.
    _kind, _reason -> :ok
  end

  defp delta(state, text) do
    state = measure(state, :llm)
    notify(state, {:delta, text})
    text = state.text <> text
    {clauses, tail} = Pipeline.clauses(state.spoken, text, Pipeline.clause_max_chars(state.voice))

    state =
      clauses
      |> Enum.reduce(%{state | text: text, tail: tail}, &clause(&2, &1))
      |> Map.put(:spoken, binary_part(text, 0, byte_size(text) - byte_size(tail)))

    state
  end

  defp tool_call(state, call) do
    notify(state, {:tool_call, call})
    state
  end

  defp model_done(state, reason) do
    # The last clause of a reply is whatever is left when the stream ends: a
    # sentence the model finished writing has been cut and spoken already.
    notify(state, {:done, reason})
    state = %{state | llm_done?: true}

    case String.trim(state.tail) do
      "" -> %{state | tail: ""}
      last -> clause(%{state | tail: ""}, last)
    end
  end

  ## clauses, and the one clause synthesis is working on

  defp clause(state, text) do
    notify(state, {:clause, text})
    say(%{state | spoken: state.spoken <> text}, text)
  end

  # A clause is handed to synthesis only once the clause before it has been
  # spoken: the silence between two clauses is then one clause's synthesis, and
  # not the reply's text still being written (LAT-3). The stage queues what it
  # is given, so a clause that arrives mid-clause waits in this queue instead.
  defp say(state, text) do
    text = String.trim(text || "")

    cond do
      text == "" or state.tts == nil -> state
      state.speaking? -> %{state | clauses: :queue.in(text, state.clauses)}
      true -> speak(state, text)
    end
  end

  defp speak(state, text) do
    TTS.say(state.tts, text)
    %{state | speaking?: true, tts_at: state.tts_at || now()}
  end

  # A clause is spoken: its text and the length of audio it produced go to the
  # call, which logs them (LOG-1) and puts the text on the page (LOG-7).
  defp spoken(state, text) do
    notify(state, {:spoken, text, state.bytes})
    state = measure(state, :tts)
    state = %{state | speaking?: false, bytes: 0}

    case :queue.out(state.clauses) do
      {{:value, next}, clauses} -> speak(%{state | clauses: clauses}, next)
      {:empty, _clauses} -> state
    end
  end

  # PIPE-7: a stage failure ends the utterance and not the call. The failure
  # goes to the call for the socket, and the assistant says so through synthesis
  # when this turn has a voice — and when the failure was not synthesis's own.
  defp fail(state, reason) do
    # Nothing more of the reply is written, and no clause it wrote is still
    # waiting: what synthesis has already been given is still said.
    state = %{state | llm_done?: true, failure: nil, speaking?: false, clauses: :queue.new()}
    state = stop_llm_stream(state)
    notify(state, {:error, reason})

    case reason do
      {:tts, _message} -> state
      _ -> clause(state, Pipeline.stage_failed_text(state.voice))
    end
  end

  defp stop_llm_stream(%{llm: nil} = state), do: state

  defp stop_llm_stream(state) do
    stop_stream(state.llm, &LLM.stop/1)
    %{state | llm: nil}
  end

  ## the audio the call is given

  defp enqueue(state, frame) do
    state = audio_bytes(state, frame)
    state = %{state | frames: :queue.in(frame, state.frames)}
    if state.playing?, do: state, else: pump(state)
  end

  # One frame per frame interval, against a deadline: the first frame of a burst
  # is written at once — it is the next thing the user hears — and the ones
  # behind it a frame apart, so the socket carries the reply at the rate it
  # plays and a barge-in lands mid-clause (LAT-2).
  defp pump(state) do
    case :queue.out(state.frames) do
      {{:value, frame}, frames} ->
        now = now()
        at = if state.next_at, do: max(state.next_at, now), else: now
        send(state.call, {:utterance_audio, state.ref, frame})
        Process.send_after(self(), :next_frame, max(at + state.frame_ms - now, 0))
        %{state | frames: frames, playing?: true, next_at: at + state.frame_ms}

      {:empty, _frames} ->
        %{state | playing?: false, next_at: nil}
    end
  end

  # The length of a clause's audio is counted as it goes past, so that the call
  # can log the clause with what it produced (LOG-1).
  defp audio_bytes(state, frame), do: %{state | bytes: state.bytes + byte_size(frame)}

  ## the end of the utterance

  defp reply_return(state) do
    state = settle(state)

    if state.finished? do
      send(state.call, {:utterance_done, state.ref})
      {:stop, :normal, state}
    else
      {:noreply, state}
    end
  end

  # The reply is over when the model is done and every clause it wrote has been
  # spoken: synthesis is closed then, and the utterance — and with it the turn
  # (PIPE-2) — ends once the audio it produced has been written out.
  defp settle(state) do
    state =
      if state.llm_done? and idle?(state) and state.tts != nil and not state.closed? do
        TTS.close(state.tts)
        %{state | closed?: true}
      else
        state
      end

    if state.llm_done? and (state.tts == nil or state.closed?) and :queue.is_empty(state.frames) and
         not state.playing? do
      %{state | finished?: true}
    else
      state
    end
  end

  defp idle?(state), do: not state.speaking? and :queue.is_empty(state.clauses)

  # What a stage took, from the request that started it to the event that ended
  # it, for the call's budget check (LAT-4).
  defp measure(state, :llm) when state.llm_at != nil do
    notify(state, {:stage, :llm, now() - state.llm_at})
    %{state | llm_at: nil}
  end

  defp measure(state, :tts) when state.tts_at != nil do
    notify(state, {:stage, :tts, now() - state.tts_at})
    %{state | tts_at: nil}
  end

  defp measure(state, _stage), do: state

  defp notify(state, event), do: send(state.call, {:utterance_reply, state.ref, event})

  defp now, do: System.monotonic_time(:millisecond)
end
