defmodule VoiceAssistant.Call do
  @moduledoc """
  One call: its socket, its voice-activity detection, its state (TURN-1) and
  the utterance it has in flight (PIPE-1).

  The state machine is the whole of this module. `:idle` waits for speech,
  `:listening` collects an utterance, `:thinking` has one in flight, and
  `:speaking` is playing its audio back. Speech detected in either of the last
  two is a barge-in (TURN-4, TURN-5): the utterance's process is terminated and
  the call is listening again before the next frame is looked at.
  """

  use GenServer, restart: :temporary

  alias VoiceAssistant.{Utterance, VAD}

  @registry VoiceAssistant.CallRegistry
  @supervisor VoiceAssistant.CallSupervisor

  def start(id, socket) do
    DynamicSupervisor.start_child(@supervisor, {__MODULE__, [id: id, socket: socket]})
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

    state = %{
      id: Keyword.fetch!(opts, :id),
      socket: Keyword.fetch!(opts, :socket),
      sample_rate: Keyword.get(settings, :sample_rate, 16_000),
      frame_ms: Keyword.get(settings, :frame_ms, 20),
      idle_timeout_ms: Keyword.get(settings, :idle_timeout_ms, 120_000),
      vad: VAD.new(Keyword.get(settings, :vad, [])),
      state: :idle,
      buffer: [],
      utterance: nil,
      utterance_pid: nil,
      sup: nil,
      stamps: %{},
      idle_timer: nil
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
  def handle_cast(:close, state), do: {:stop, :normal, state}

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

    send(state.socket, {:voice, {:timing, first_audio_ms(state)}})
    {:noreply, state}
  end

  def handle_info({:utterance_audio, _ref, _frame}, state), do: {:noreply, state}
  def handle_info({:utterance_done, _ref}, state), do: {:noreply, state}

  def handle_info(:idle_timeout, state) do
    if state.state == :idle do
      notify(state, {:call_end, :idle_timeout})
      {:stop, :normal, state}
    else
      {:noreply, arm_idle(state)}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  ## the state machine

  defp frame(state, frame) do
    {vad, event} = VAD.push(state.vad, frame)
    state = %{state | vad: vad}

    case event do
      :speech_start -> speech_start(state, frame)
      :speech_end -> speech_end(state)
      :none -> collect(state, frame)
    end
  end

  defp collect(%{state: :listening} = state, frame), do: %{state | buffer: [frame | state.buffer]}
  defp collect(state, _frame), do: state

  defp speech_start(state, frame) do
    state =
      if state.state in [:speaking, :thinking], do: interrupt(state, :barge_in), else: state

    state
    |> Map.put(:state, :listening)
    |> Map.put(:buffer, [frame])
    |> notify_state()
  end

  defp speech_end(%{state: :listening} = state) do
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

    notify(state, {:final, %{transcript: ""}})

    state
    |> Map.put(:utterance, ref)
    |> Map.put(:utterance_pid, pid)
    |> notify_state()
  end

  defp speech_end(state), do: state

  defp interrupt(state, reason) do
    if state.utterance_pid, do: DynamicSupervisor.terminate_child(state.sup, state.utterance_pid)

    if state.state == :speaking, do: notify(state, {:interrupted, %{reason: reason}})

    %{state | utterance: nil, utterance_pid: nil, buffer: []}
  end

  ## bookkeeping

  defp notify_state(state) do
    notify(state, {:state, state.state})
    state
  end

  defp notify(%{socket: socket}, event) when is_pid(socket), do: send(socket, {:voice, event})
  defp notify(_state, _event), do: :ok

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
