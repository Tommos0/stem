defmodule VoiceAssistant.VAD do
  @moduledoc """
  Energy voice-activity detection with hysteresis (TURN-3).

  Speech starts when a frame's level clears `:speech_threshold`, and ends when
  it has stayed under `:end_threshold` for `:silence_ms`. Two thresholds rather
  than one, because a single one starts and ends an utterance on the same
  breath.
  """

  alias VoiceAssistant.Audio

  defstruct sample_rate: 16_000,
            frame_ms: 20,
            speech_threshold: 0.045,
            end_threshold: 0.02,
            silence_ms: 800,
            speaking?: false,
            quiet_ms: 0

  @type event :: :none | :speech_start | :speech_end
  @type t :: %__MODULE__{}

  def new(opts \\ []), do: struct(__MODULE__, opts)

  def speaking?(%__MODULE__{speaking?: speaking?}), do: speaking?

  @doc "Feeds one frame. Returns the detector's new state and what happened."
  @spec push(t(), binary()) :: {t(), event()}
  def push(%__MODULE__{} = vad, frame) do
    level = Audio.rms(frame)

    cond do
      not vad.speaking? and level >= vad.speech_threshold ->
        {%{vad | speaking?: true, quiet_ms: 0}, :speech_start}

      vad.speaking? and level < vad.end_threshold ->
        quiet = vad.quiet_ms + vad.frame_ms

        if quiet >= vad.silence_ms do
          {%{vad | speaking?: false, quiet_ms: 0}, :speech_end}
        else
          {%{vad | quiet_ms: quiet}, :none}
        end

      true ->
        {%{vad | quiet_ms: 0}, :none}
    end
  end
end
