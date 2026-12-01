defmodule VoiceAssistant.VAD do
  @moduledoc """
  Voice-activity detection as a call runs it (TURN-3, TURN-13).

  A detector decides when the user's speech starts and ends from the inbound
  frames, and how much of what it heard was really speech (TURN-10, TURN-11).
  Which detector a call runs is configuration: the level-based one on the frames
  (`VoiceAssistant.VAD.Energy`), or a model-based one that scores them
  (`VoiceAssistant.VAD.Silero`, `specs/sherpa.md`, SHERPA-9), and the service's
  model-based one is what a call runs when none is named, as the tree ships it
  (SHERPA-16). The hysteresis is
  `VoiceAssistant.VAD.Policy` whichever it is, so which detector a call runs
  changes what the audio is judged by and not what the judgement is.

  The level of the audio just fed is kept, so the call can say what it heard at
  the moment it decided: the onset line a strange call is read from (LOG-3). For
  a model-based detector that number is a score and not a level (SHERPA-10).

  A detector may fail to decide at all — a model does not answer — and then it
  answers `{:error, message}` naming itself: the call logs it and counts the
  audio as no speech, so a detector that is down costs a reply rather than the
  call, and a call nothing is being said in ends by its own timeout (TURN-9,
  SHERPA-13).
  """

  @type event :: :none | :speech_start | :speech_end | {:error, String.t()}
  @type t :: %__MODULE__{provider: module(), detector: term()}

  defstruct provider: VoiceAssistant.VAD.Silero, detector: nil

  @doc "The detector's own state, which it alone reads."
  @callback new(opts :: keyword()) :: term()
  @callback push(state :: term(), frame :: binary()) :: {term(), event()}
  @callback speaking?(state :: term()) :: boolean()
  @callback spoken_ms(state :: term()) :: non_neg_integer()
  @callback level(state :: term()) :: float()
  @callback end_threshold(state :: term()) :: number()
  @callback close(state :: term()) :: :ok

  @doc """
  A detector under `opts`: whatever the configured `:provider` is handed
  (TURN-13), the service's model-based one when none is named (SHERPA-16).
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    provider = Keyword.get(opts, :provider) || VoiceAssistant.VAD.Silero
    %__MODULE__{provider: provider, detector: provider.new(opts)}
  end

  @doc "Feeds one frame. Returns the detector's new state and what happened."
  @spec push(t(), binary()) :: {t(), event()}
  def push(%__MODULE__{provider: provider, detector: detector}, frame) do
    {detector, event} = provider.push(detector, frame)
    {%__MODULE__{provider: provider, detector: detector}, event}
  end

  @spec speaking?(t()) :: boolean()
  def speaking?(%__MODULE__{provider: provider, detector: detector}),
    do: provider.speaking?(detector)

  @doc """
  How much of the utterance was audio the detector called speech, in
  milliseconds (TURN-11).
  """
  @spec spoken_ms(t()) :: non_neg_integer()
  def spoken_ms(%__MODULE__{provider: provider, detector: detector}),
    do: provider.spoken_ms(detector)

  @doc "The level — or the score — of the audio last fed (LOG-3, SHERPA-10)."
  @spec level(t()) :: float()
  def level(%__MODULE__{provider: provider, detector: detector}), do: provider.level(detector)

  @doc """
  The level under which audio counts as silence for the hold between two
  utterances (TURN-12).
  """
  @spec end_threshold(t()) :: number()
  def end_threshold(%__MODULE__{provider: provider, detector: detector}),
    do: provider.end_threshold(detector)

  @doc """
  Ends the detector: whatever it was holding is released, and a model-based one
  tells the service to drop this call's state (SHERPA-11).
  """
  @spec close(t()) :: :ok
  def close(%__MODULE__{provider: provider, detector: detector}), do: provider.close(detector)
end
