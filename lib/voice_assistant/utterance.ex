defmodule VoiceAssistant.Utterance do
  @moduledoc """
  One utterance's outbound audio (PIPE-2).

  A supervised child of the call, paced one frame per `:frame_ms`, so that it
  can be shut down mid-word: a barge-in terminates this process and the audio
  stops arriving at the socket, rather than a writer that has to notice a flag.

  For now it plays the utterance back — the echo provider of phase 2
  (`specs/plans/build-order.md`) — so the whole path works with no vendor.
  """

  use GenServer, restart: :temporary

  alias VoiceAssistant.Audio

  @doc "Starts one utterance under `supervisor`; returns its pid and reference."
  def start(supervisor, opts) do
    ref = make_ref()

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, Keyword.put(opts, :ref, ref)}) do
      {:ok, pid} -> {:ok, pid, ref}
      other -> other
    end
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    audio = Keyword.fetch!(opts, :audio)
    sample_rate = Keyword.get(opts, :sample_rate, 16_000)
    frame_ms = Keyword.get(opts, :frame_ms, 20)

    state = %{
      ref: Keyword.fetch!(opts, :ref),
      call: Keyword.fetch!(opts, :call),
      frame_ms: frame_ms,
      chunks: Audio.frames(audio, sample_rate, frame_ms),
      next_at: now()
    }

    {:ok, state, {:continue, :next}}
  end

  @impl true
  def handle_continue(:next, %{chunks: []} = state) do
    send(state.call, {:utterance_done, state.ref})
    {:stop, :normal, state}
  end

  def handle_continue(:next, state) do
    [chunk | rest] = state.chunks
    send(state.call, {:utterance_audio, state.ref, chunk})
    {:noreply, pace(%{state | chunks: rest})}
  end

  @impl true
  def handle_info(:next, state), do: {:noreply, state, {:continue, :next}}

  # One frame per `:frame_ms` against a monotonic deadline, not one frame per
  # `:frame_ms` *since the last one*: relative timers add the scheduler's own
  # lateness to every frame, so a 20 ms frame arrives every 20.6 ms and the
  # browser plays a gap between each pair. A deadline that falls behind sends
  # the late frame at once and catches up.
  defp pace(state) do
    current = now()
    next_at = max(state.next_at + state.frame_ms, current)
    Process.send_after(self(), :next, next_at - current)
    %{state | next_at: next_at}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
