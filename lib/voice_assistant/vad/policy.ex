defmodule VoiceAssistant.VAD.Policy do
  @moduledoc """
  The hysteresis every voice-activity detector applies (TURN-3, TURN-10,
  TURN-11).

  Two thresholds rather than one, because a single one starts and ends an
  utterance on the same breath: speech starts only after a run of audio above
  `:speech_threshold` has accumulated for `:onset_confirm_ms`, and an utterance
  ends only after the level has stayed under `:end_threshold` for `:silence_ms`.
  A dip under the threshold before the run is confirmed breaks it, so a keypress
  or a door is not speech (TURN-10). How much of the utterance was above the
  threshold is kept as well, so a call can drop what is too short to be worth
  transcribing (TURN-11).

  What a detector feeds it is whatever its own source gives per stretch of audio
  — the root-mean-square level of a frame for the energy detector, a model's
  score for a model-based one (`specs/sherpa.md`, SHERPA-10) — and what is
  decided here does not care which, as long as the thresholds are read on the
  same scale (TURN-13).

  The silence window is counted in the milliseconds of audio that arrive, taken
  from the length of what is fed, not from a configured frame size: the
  transport allows frames up to 100 ms (`specs/transport.md`, XPORT-2), so a
  window counted per frame rather than per millisecond would stretch to four
  seconds for a browser that sends 100 ms frames.
  """

  defstruct speech_threshold: 0.045,
            end_threshold: 0.02,
            silence_ms: 800,
            onset_confirm_ms: 120,
            speaking?: false,
            quiet_ms: 0,
            speech_ms: 0,
            spoken_ms: 0

  @type event :: :none | :speech_start | :speech_end
  @type t :: %__MODULE__{}

  @doc "A policy under `opts`, with the defaults of the detector that built it."
  @spec new(keyword()) :: t()
  def new(opts \\ []), do: struct(__MODULE__, opts)

  def speaking?(%__MODULE__{speaking?: speaking?}), do: speaking?

  @doc """
  How much of the utterance was audio above the speech threshold, in
  milliseconds (TURN-11).
  """
  @spec spoken_ms(t()) :: non_neg_integer()
  def spoken_ms(%__MODULE__{spoken_ms: spoken}), do: spoken

  @doc """
  Feeds one stretch of audio at `level`, `ms` long. Returns the policy's new
  state and what happened.
  """
  @spec step(t(), float(), non_neg_integer()) :: {t(), event()}
  def step(%__MODULE__{} = policy, level, ms) do
    cond do
      not policy.speaking? and level >= policy.speech_threshold ->
        onset(policy, ms)

      not policy.speaking? ->
        # A stretch under the threshold breaks the run: onset is audio that stays
        # above it rather than audio that visited it (TURN-10).
        {%{policy | speech_ms: 0}, :none}

      level < policy.end_threshold ->
        quiet = policy.quiet_ms + ms

        if quiet >= policy.silence_ms do
          {%{policy | speaking?: false, quiet_ms: 0}, :speech_end}
        else
          {%{policy | quiet_ms: quiet}, :none}
        end

      true ->
        # Neither speech nor silence: it holds the utterance open, and only what
        # clears the threshold counts as speech (TURN-11).
        spoken =
          if level >= policy.speech_threshold, do: policy.spoken_ms + ms, else: policy.spoken_ms

        {%{policy | quiet_ms: 0, spoken_ms: spoken}, :none}
    end
  end

  # The run of audio above the threshold that has to accumulate before the
  # detector calls it speech (TURN-10). What it spans is the utterance's first
  # speech, so the minimum counts it (TURN-11).
  defp onset(policy, ms) do
    run = policy.speech_ms + ms

    if run >= policy.onset_confirm_ms do
      {%{policy | speaking?: true, quiet_ms: 0, speech_ms: 0, spoken_ms: run}, :speech_start}
    else
      {%{policy | speech_ms: run}, :none}
    end
  end
end
