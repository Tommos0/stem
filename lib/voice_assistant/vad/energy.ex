defmodule VoiceAssistant.VAD.Energy do
  @moduledoc """
  Energy voice-activity detection: the root-mean-square level of each frame,
  judged by `VoiceAssistant.VAD.Policy` (TURN-3, TURN-10, TURN-11).

  This is the detector a call runs when configuration names none (TURN-13). It
  is enough for a quiet room and cheap enough to run on every frame, and it is
  the reference the model-based detector is held to: its thresholds are levels,
  where a model's are scores (SHERPA-10).
  """

  @behaviour VoiceAssistant.VAD

  alias VoiceAssistant.Audio
  alias VoiceAssistant.VAD.Policy

  defstruct sample_rate: 16_000, frame_ms: 20, policy: %Policy{}, level: 0.0

  @type t :: %__MODULE__{}

  @impl true
  def new(opts \\ []) do
    %__MODULE__{
      sample_rate: Keyword.get(opts, :sample_rate, 16_000),
      frame_ms: Keyword.get(opts, :frame_ms, 20),
      # This detector's own defaults, under whatever the call configured
      # (TURN-3, TURN-13).
      policy:
        Policy.new(
          Keyword.take(opts, [:speech_threshold, :end_threshold, :silence_ms, :onset_confirm_ms])
        )
    }
  end

  @impl true
  def push(%__MODULE__{} = detector, frame) do
    level = Audio.rms(frame)
    {policy, event} = Policy.step(detector.policy, level, duration_ms(detector, frame))
    {%{detector | policy: policy, level: level}, event}
  end

  @impl true
  def speaking?(%__MODULE__{policy: policy}), do: Policy.speaking?(policy)

  @impl true
  def spoken_ms(%__MODULE__{policy: policy}), do: Policy.spoken_ms(policy)

  @impl true
  def level(%__MODULE__{level: level}), do: level

  @impl true
  def end_threshold(%__MODULE__{policy: policy}), do: policy.end_threshold

  @impl true
  def close(%__MODULE__{}), do: :ok

  # What a frame really is, in milliseconds of audio; `frame_ms` is only the
  # answer for a frame that carries none.
  defp duration_ms(%__MODULE__{sample_rate: rate, frame_ms: fallback}, frame) do
    case byte_size(frame) do
      0 -> fallback
      bytes -> round(bytes / 2 * 1000 / rate)
    end
  end
end
