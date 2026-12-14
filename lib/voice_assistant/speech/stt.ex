defmodule VoiceAssistant.Speech.STT do
  @moduledoc """
  Speech to text as a stage (PROV-1 to PROV-3, PROV-7).

  A stage is opened for one utterance, fed that utterance's audio as it arrives,
  and closed — at the end of the speech, or at any moment when the utterance is
  cancelled (`specs/pipeline.md`, PIPE-6). What it emits is hypotheses:
  `{:partial, text}` while the user is still speaking, and one `{:final, text}`
  when it is closed.

  A provider supplies two things: `open/3`, which is the stage's settings and
  its key (PROV-7), and `transcribe/2`, one buffer of audio turned into the
  hypothesis for it. Everything else — the audio, the pacing of the partials,
  the cancellation and the event delivery — is
  `VoiceAssistant.Speech.STT.Stream`, so every HTTP vendor shares it.
  """

  alias VoiceAssistant.Speech.STT.Stream

  @type event ::
          {:partial, String.t()}
          | {:final, String.t()}
          | {:request, %{kind: :partial | :final, audio_ms: non_neg_integer()}}
          | {:error, term()}

  @doc "The provider's defaults, under which the stage's settings are merged (PROV-6)."
  @callback defaults() :: keyword()

  @doc """
  The budget this provider's stage is held to (LAT-9), when it declares one.

  The number is the provider's own and not the machine's, because what a stage
  costs depends on what it answers with: a local voice answers a clause whole,
  counted when its last frame arrives, where a vendor's first frame is all the
  path waits for. A provider that declares nothing here has no budget — its
  stage cannot be over a share nobody named.
  """
  @callback budget() :: keyword()

  @optional_callbacks budget: 0

  @doc """
  Whether this provider could transcribe an utterance now (PROV-17).

  A call that is pointed at another recogniser while it runs settles it before it
  takes it (`specs/hearing.md`, HEAR-6), so the question is the one a key or a
  service can answer without audio: `:ok`, or the reason it could not, naming
  what is missing. A provider that does not answer it is one taken as able.
  """
  @callback available(settings :: keyword()) :: :ok | {:error, String.t()}

  @optional_callbacks available: 1

  @doc """
  Opens a stream for one utterance, sending `{tag, event}` to `owner`.

  A stage that cannot be opened at all — a missing key, say — answers
  `{:error, message}` naming the stage rather than raising (PROV-7).
  """
  @callback open(owner :: pid(), tag :: term(), settings :: keyword()) ::
              {:ok, Stream.t()} | {:error, String.t()}

  @doc "One buffer of audio, as the hypothesis for it (PROV-2, PROV-3, PROV-9)."
  @callback transcribe(audio :: binary(), settings :: keyword()) ::
              {:ok, String.t()} | {:error, term()}

  @doc """
  Opens `provider`'s stream for one utterance, sending `{tag, event}` to `owner`
  (PROV-2).
  """
  @spec open(module(), pid(), term(), keyword()) :: {:ok, Stream.t()} | {:error, String.t()}
  def open(provider, owner, tag, settings), do: provider.open(owner, tag, settings)

  @doc """
  Whether `provider` could transcribe an utterance now (PROV-17).

  Nothing is opened and no audio is given to answer it, so a caller may ask
  before it points a call at the provider. A provider that does not export
  `available/1` is one taken as able, and one that raises on the question is a
  reason rather than a crash (PROV-9).
  """
  @spec available(module(), keyword()) :: :ok | {:error, String.t()}
  def available(provider, settings) do
    if Code.ensure_loaded?(provider) and function_exported?(provider, :available, 1) do
      try do
        provider.available(settings)
      rescue
        error ->
          {:error,
           "#{inspect(provider)} could not say whether it could hear: #{Exception.message(error)}"}
      end
    else
      :ok
    end
  end

  @doc "Feeds a chunk of the utterance's audio to a stream (PROV-2)."
  @spec push(Stream.t(), binary()) :: :ok
  def push(stream, audio), do: Stream.push(stream, audio)

  @doc """
  Closes a stream, which emits the final hypothesis of the audio so far
  (PROV-2, PROV-3).
  """
  @spec close(Stream.t()) :: :ok
  def close(stream), do: Stream.close(stream)

  @doc """
  Stops a stream without asking it for anything more: what a cancelled utterance
  does, so that nothing is left to be read later (PIPE-6).
  """
  @spec stop(Stream.t()) :: :ok
  def stop(stream), do: Stream.stop(stream)
end
