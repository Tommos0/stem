defmodule VoiceAssistant.VAD do
  @moduledoc """
  Energy voice-activity detection with hysteresis (TURN-3).

  Speech starts when frames above `:speech_threshold` have accumulated for
  `:onset_confirm_ms` — a run, not one frame that visited the threshold, so a
  keypress or a door is not speech (TURN-10) — and ends when the level has
  stayed under `:end_threshold` for `:silence_ms`. Two thresholds rather than
  one, because a single one starts and ends an utterance on the same breath.

  How much of the utterance was above the threshold is kept as well, so that the
  call can drop what is too short to be worth transcribing (TURN-11).

  The level of the frame just fed is kept on the struct, so the call can say
  what it heard at the moment it decided: the onset line a strange call is read
  from (LOG-3).

  The silence window is counted in the milliseconds of audio that arrive, taken
  from each frame's own length, not from a configured frame size: the transport
  allows frames up to 100 ms (`specs/transport.md`, XPORT-2), so a window
  counted per frame rather than per millisecond would stretch to four seconds
  for a browser that sends 100 ms frames.
  """

  alias VoiceAssistant.Audio

  defstruct sample_rate: 16_000,
            frame_ms: 20,
            speech_threshold: 0.045,
            end_threshold: 0.02,
            silence_ms: 800,
            onset_confirm_ms: 120,
            speaking?: false,
            quiet_ms: 0,
            speech_ms: 0,
            spoken_ms: 0,
            level: 0.0

  @type event :: :none | :speech_start | :speech_end
  @type t :: %__MODULE__{}

  def new(opts \\ []), do: struct(__MODULE__, opts)

  def speaking?(%__MODULE__{speaking?: speaking?}), do: speaking?

  @doc """
  How much of the utterance was audio above the speech threshold, in
  milliseconds (TURN-11).
  """
  @spec spoken_ms(t()) :: non_neg_integer()
  def spoken_ms(%__MODULE__{spoken_ms: spoken}), do: spoken

  @doc "Feeds one frame. Returns the detector's new state and what happened."
  @spec push(t(), binary()) :: {t(), event()}
  def push(%__MODULE__{} = vad, frame) do
    level = Audio.rms(frame)
    ms = duration_ms(vad, frame)
    vad = %{vad | level: level}

    cond do
      not vad.speaking? and level >= vad.speech_threshold ->
        onset(vad, ms)

      not vad.speaking? ->
        # A frame under the threshold breaks the run: onset is audio that stays
        # above it rather than audio that visited it (TURN-10).
        {%{vad | speech_ms: 0}, :none}

      level < vad.end_threshold ->
        quiet = vad.quiet_ms + ms

        if quiet >= vad.silence_ms do
          {%{vad | speaking?: false, quiet_ms: 0}, :speech_end}
        else
          {%{vad | quiet_ms: quiet}, :none}
        end

      true ->
        # Neither speech nor silence: it holds the utterance open, and only what
        # clears the threshold counts as speech (TURN-11).
        spoken = if level >= vad.speech_threshold, do: vad.spoken_ms + ms, else: vad.spoken_ms
        {%{vad | quiet_ms: 0, spoken_ms: spoken}, :none}
    end
  end

  # The run of audio above the threshold that has to accumulate before the
  # detector calls it speech (TURN-10). What it spans is the utterance's first
  # speech, so the minimum counts it (TURN-11).
  defp onset(vad, ms) do
    run = vad.speech_ms + ms

    if run >= vad.onset_confirm_ms do
      {%{vad | speaking?: true, quiet_ms: 0, speech_ms: 0, spoken_ms: run}, :speech_start}
    else
      {%{vad | speech_ms: run}, :none}
    end
  end

  # What a frame really is, in milliseconds of audio; `frame_ms` is only the
  # answer for a frame that carries none.
  defp duration_ms(%__MODULE__{sample_rate: rate, frame_ms: fallback}, frame) do
    case byte_size(frame) do
      0 -> fallback
      bytes -> round(bytes / 2 * 1000 / rate)
    end
  end
end
