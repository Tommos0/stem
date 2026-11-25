defmodule VoiceAssistant.Call do
  @moduledoc """
  One call: its socket, its voice-activity detection, its state (TURN-1) and
  the utterance it has in flight (PIPE-1).

  The state machine is the whole of this module. `:idle` waits for speech,
  `:listening` collects an utterance and feeds its audio to speech to text as
  it arrives (PROV-3), `:thinking` has one in flight, and `:speaking` is playing
  its audio back. Speech detected in either of the last
  two is a barge-in (TURN-4, TURN-5): the utterance's process is terminated and
  the call is listening again before the next frame is looked at.
  """

  use GenServer, restart: :temporary

  alias VoiceAssistant.{CallLog, Providers, Utterance, VAD}
  alias VoiceAssistant.Speech.STT

  @registry VoiceAssistant.CallRegistry
  @supervisor VoiceAssistant.CallSupervisor

  @doc """
  Starts a call. `opts` are the call's own (`:id`, `:socket`) and, for a test
  that wants a stage of its own, that stage's settings under `:stt`.
  """
  def start(id, socket, opts \\ []) do
    DynamicSupervisor.start_child(@supervisor, {__MODULE__, [id: id, socket: socket] ++ opts})
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: via(Keyword.fetch!(opts, :id)))
  end

  def via(id), do: {:via, Registry, {@registry, id}}

  @doc "Feeds one inbound audio frame."
  def audio(id, frame), do: GenServer.cast(via(id), {:audio, frame})

  def close(id), do: GenServer.cast(via(id), :close)

  @doc "The call's state, or `nil` for a call that is not running."
  def state(id) do
    GenServer.call(via(id), :state)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(opts) do
    settings = Application.get_env(:voice_assistant, :voice, [])
    stt = Providers.settings(:stt) |> Keyword.merge(Keyword.get(opts, :stt, []))

    state = %{
      id: Keyword.fetch!(opts, :id),
      socket: Keyword.fetch!(opts, :socket),
      sample_rate: Keyword.get(settings, :sample_rate, 16_000),
      frame_ms: Keyword.get(settings, :frame_ms, 20),
      idle_timeout_ms: Keyword.get(settings, :idle_timeout_ms, 120_000),
      vad: VAD.new(Keyword.get(settings, :vad, [])),
      started_at: now(),
      state: :idle,
      buffer: [],
      pending: [],
      pre_roll_ms: Keyword.get(opts, :pre_roll_ms, Keyword.get(settings, :pre_roll_ms, 300)),
      min_utterance_ms:
        Keyword.get(opts, :min_utterance_ms, Keyword.get(settings, :min_utterance_ms, 240)),
      utterance: nil,
      utterance_pid: nil,
      sup: nil,
      stamps: %{},
      idle_timer: nil,
      stt_provider: Keyword.fetch!(stt, :provider),
      stt_settings: stt,
      stt: nil,
      stt_tag: nil
    }

    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    state
    |> Map.put(:sup, sup)
    |> notify_state()
    |> arm_idle()
    |> then(&{:ok, &1})
  end

  @impl true
  def handle_call(:state, _from, state), do: {:reply, state.state, state}

  @impl true
  def handle_cast({:audio, frame}, state), do: {:noreply, frame(state, frame)}
  def handle_cast(:close, state), do: {:stop, :normal, stop_stage(state)}

  @impl true
  def handle_info({:utterance_audio, ref, frame}, %{utterance: ref} = state) do
    state =
      if state.state == :thinking,
        do: state |> stamp(:first_audio_at) |> Map.put(:state, :speaking) |> notify_state(),
        else: state

    send(state.socket, {:voice, {:audio, frame}})
    {:noreply, state}
  end

  def handle_info({:utterance_done, ref}, %{utterance: ref} = state) do
    state =
      state
      |> Map.put(:state, :listening)
      |> Map.put(:utterance, nil)
      |> Map.put(:utterance_pid, nil)
      |> notify_state()
      |> arm_idle()

    ms = first_audio_ms(state)

    state = log(state, "timing", if(ms, do: "#{ms} ms to first audio", else: "no first audio"))

    send(state.socket, {:voice, {:timing, ms}})
    {:noreply, state}
  end

  def handle_info({:utterance_audio, _ref, _frame}, state), do: {:noreply, state}
  def handle_info({:utterance_done, _ref}, state), do: {:noreply, state}

  def handle_info(:idle_timeout, state) do
    if state.state == :idle do
      state = log(state, "call_end", "idle timeout")
      notify(state, {:call_end, :idle_timeout})
      {:stop, :normal, stop_stage(state)}
    else
      {:noreply, arm_idle(state)}
    end
  end

  # The speech-to-text stage's hypotheses (PROV-3): a partial while the user is
  # still speaking, the final when the utterance ends, and an error for a stage
  # that failed (PROV-9, PIPE-7). The tag is the utterance's, so a hypothesis
  # from a stage the call has moved on from is not the call's business.
  def handle_info({tag, {:partial, text}}, %{stt_tag: tag} = state) do
    notify(state, {:partial, %{transcript: text}})
    {:noreply, log(state, "stt", "partial #{inspect(text)}")}
  end

  def handle_info({tag, {:final, text}}, %{stt_tag: tag} = state) do
    notify(state, {:final, %{transcript: text}})
    {:noreply, log(%{state | stt: nil, stt_tag: nil}, "stt", "final #{inspect(text)}")}
  end

  # What the stage asked its vendor, and with how much audio (LOG-1).
  def handle_info({tag, {:request, %{kind: kind, audio_ms: ms}}}, %{stt_tag: tag} = state) do
    {:noreply, log(state, "stt", "#{kind} request, #{ms} ms of audio")}
  end

  # A stage that failed is stopped rather than merely forgotten: left running
  # it would go on asking its vendor about the utterance for the rest of the
  # call, invisibly, which is how one failure becomes a rate limit (PROV-7,
  # PROV-9, PIPE-6).
  def handle_info({tag, {:error, reason}}, %{stt_tag: tag} = state) do
    notify(state, {:error, reason})
    {:noreply, state |> stop_stage() |> log("error", inspect(reason))}
  end

  def handle_info(_other, state), do: {:noreply, state}

  ## the state machine

  defp frame(state, frame) do
    {vad, event} = VAD.push(state.vad, frame)
    state = %{state | vad: vad}

    case event do
      :speech_start ->
        state |> log("speech", "start, level #{CallLog.level(vad.level)}") |> speech_start(frame)

      :speech_end ->
        state |> log("speech", "end, level #{CallLog.level(vad.level)}") |> speech_end()

      :none ->
        collect(state, frame)
    end
  end

  # Mid-utterance a frame joins the buffer; between utterances only the pre-roll
  # is kept, so a confirmed onset begins with the sound that announced it
  # (TURN-10) and a call that sits quiet holds a bounded amount of audio.
  defp collect(state, frame) do
    if VAD.speaking?(state.vad) do
      state |> Map.put(:buffer, [frame | state.buffer]) |> push(frame)
    else
      Map.put(state, :pending, pre_roll(state.pending, frame, state))
    end
  end

  # The newest frames that fit in `:pre_roll_ms`, newest first like the buffer.
  defp pre_roll(pending, frame, state) do
    limit = div(state.sample_rate * 2 * state.pre_roll_ms, 1000)
    trim([frame | pending], limit)
  end

  defp trim(frames, limit), do: trim(frames, limit, 0)

  defp trim([], _limit, _bytes), do: []

  defp trim([frame | older], limit, bytes) do
    if bytes + byte_size(frame) <= limit,
      do: [frame | trim(older, limit, bytes + byte_size(frame))],
      else: []
  end

  defp speech_start(state, frame) do
    state =
      if state.state in [:speaking, :thinking], do: interrupt(state, :barge_in), else: state

    # The pre-roll is the utterance's first audio, so confirming the onset costs
    # no syllable; the stage is fed from the front of it (TURN-10).
    buffer = [frame | state.pending]

    state =
      state
      |> open_stage()
      |> Map.merge(%{state: :listening, buffer: buffer, pending: []})
      |> notify_state()

    Enum.each(Enum.reverse(buffer), &push(state, &1))
    state
  end

  defp speech_end(%{state: :listening} = state) do
    if VAD.spoken_ms(state.vad) < state.min_utterance_ms do
      discard(state)
    else
      end_of_speech(state)
    end
  end

  defp speech_end(state), do: state

  # Too little speech to be worth a request: the stage is stopped rather than
  # closed, so no vendor is asked for a final, nothing is transcribed and the
  # call does not move (TURN-11).
  defp discard(state) do
    state
    |> Map.merge(%{buffer: [], pending: []})
    |> stop_stage()
    |> log("utterance", "discarded, #{VAD.spoken_ms(state.vad)} ms of speech")
  end

  defp end_of_speech(state) do
    audio = state.buffer |> Enum.reverse() |> IO.iodata_to_binary()

    state =
      state
      |> Map.put(:buffer, [])
      |> Map.put(:state, :thinking)
      |> stamp(:speech_end_at)

    {:ok, pid, ref} =
      Utterance.start(state.sup,
        call: self(),
        audio: audio,
        sample_rate: state.sample_rate,
        frame_ms: state.frame_ms
      )

    state
    |> close_stage()
    |> Map.put(:utterance, ref)
    |> Map.put(:utterance_pid, pid)
    |> notify_state()
  end

  defp interrupt(state, reason) do
    state = log(state, "barge_in", "spoken over while #{state.state}")

    if state.utterance_pid, do: DynamicSupervisor.terminate_child(state.sup, state.utterance_pid)

    if state.state == :speaking, do: notify(state, {:interrupted, %{reason: reason}})

    state
    |> stop_stage()
    |> Map.merge(%{utterance: nil, utterance_pid: nil, buffer: []})
  end

  ## the speech-to-text stage

  # One stage per utterance: opened when the speech starts, fed its audio as it
  # arrives, and closed when the utterance ends (PROV-3, PIPE-6). A stage that
  # cannot be opened at all — no key, say — is reported and the call carries on
  # without one (PROV-7, PIPE-7).
  defp open_stage(state) do
    tag = make_ref()

    case STT.open(state.stt_provider, self(), tag, state.stt_settings) do
      {:ok, stt} ->
        state
        |> log("stt", "open #{inspect(state.stt_provider)}, #{state.stt_settings[:model]}")
        |> Map.merge(%{stt: stt, stt_tag: tag})

      {:error, message} ->
        state = log(state, "stt", "open failed: #{message}")
        notify(state, {:error, {:stt, message}})
        %{state | stt: nil, stt_tag: nil}
    end
  end

  defp push(%{stt: nil} = state, _frame), do: state

  defp push(%{stt: stt} = state, frame) do
    STT.push(stt, frame)
    state
  end

  # Closing asks the stage for the final hypothesis of the utterance (PROV-3).
  defp close_stage(%{stt: nil} = state), do: state

  defp close_stage(%{stt: stt} = state) do
    STT.close(stt)
    log(state, "stt", "close")
  end

  # A cancelled utterance abandons its stage rather than asking it for anything
  # more (PIPE-6).
  defp stop_stage(%{stt: nil} = state), do: state

  defp stop_stage(%{stt: stt} = state) do
    STT.stop(stt)
    %{state | stt: nil, stt_tag: nil}
  end

  ## bookkeeping

  defp notify_state(state) do
    notify(state, {:state, state.state})
    log(state, "state", to_string(state.state))
  end

  defp notify(%{socket: socket}, event) when is_pid(socket), do: send(socket, {:voice, event})
  defp notify(_state, _event), do: :ok

  # One line per event for the page's log (LOG-1, LOG-2). Nothing waits on it:
  # it is a message to the socket like any other control event (LOG-4).
  defp log(state, kind, text) do
    notify(state, {:log, CallLog.line(state.started_at, kind, text)})
    state
  end

  defp stamp(state, key), do: %{state | stamps: Map.put(state.stamps, key, now())}

  defp now, do: System.monotonic_time(:millisecond)

  defp first_audio_ms(state) do
    with end_at when end_at != nil <- state.stamps[:speech_end_at],
         first_at when first_at != nil <- state.stamps[:first_audio_at] do
      first_at - end_at
    else
      _ -> nil
    end
  end

  defp arm_idle(state) do
    if state.idle_timer, do: Process.cancel_timer(state.idle_timer)

    timer =
      if state.idle_timeout_ms,
        do: Process.send_after(self(), :idle_timeout, state.idle_timeout_ms)

    %{state | idle_timer: timer}
  end
end
