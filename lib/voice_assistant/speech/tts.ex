defmodule VoiceAssistant.Speech.TTS do
  @moduledoc """
  Text to speech as a stage (PROV-1, PROV-2, PROV-5).

  A stage is opened for one reply, fed the clauses the pipeline cuts out of it,
  and closed — at the end of the reply, or at any moment when the reply is
  cancelled (`specs/pipeline.md`, PIPE-6). One clause is one request to the
  vendor, so the first clause is being spoken while the model is still writing
  the rest of the reply (PIPE-4, `specs/latency.md`, LAT-3).

  What a stage emits, as `{tag, event}` to the owner it was opened for:

    * `{:audio, pcm}` — PCM16 16 kHz mono little-endian, the format the
      transport writes (`specs/transport.md`, XPORT-3), so nothing downstream
      resamples. Whatever rate the vendor answers at is the provider's problem
      and not the pipeline's.
    * `{:spoken, text}` — that clause's audio is complete. The pipeline cuts the
      next clause on it (LAT-3) and knows from it what was really spoken
      (`specs/turn-taking.md`, TURN-6).
    * `{:error, reason}` — a failure, which the pipeline reports and survives
      (PROV-9, PIPE-7); never a crash.

  A provider supplies two things: `open/3`, which is the stage's settings and
  its key (PROV-7), and `synthesize/3`, one clause of text turned into the audio
  for it — handed over as the vendor writes it, so the stage can speak the
  clause before the vendor has finished it (`specs/providers.md`, PROV-12). The
  queue, the ordering, the framing and the cancellation are
  `VoiceAssistant.Speech.TTS.Stream`, so every provider shares them.
  """

  alias VoiceAssistant.Speech.TTS.Stream

  @type event :: {:audio, binary()} | {:spoken, String.t()} | {:error, term()}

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
  Opens a stream for one reply, sending `{tag, event}` to `owner`.

  A stage that cannot be opened at all — a missing key, say — answers
  `{:error, message}` naming the stage rather than raising (PROV-7).
  """
  @callback open(owner :: pid(), tag :: term(), settings :: keyword()) ::
              {:ok, Stream.t()} | {:error, String.t()}

  @doc """
  One clause of text: the provider hands `sink` the PCM16 mono at the
  transport's rate as its vendor writes it — each stretch of it as it arrives,
  and not the whole clause at the end (PROV-12) — answers `{:ok, :spoken}` once
  the whole of it has been handed over, and an error term rather than a raise
  when it cannot be spoken (PROV-5, PROV-9).

  Where a vendor answers at a rate other than the transport's, the provider is
  the one that brings it to the transport's rate (XPORT-3).
  """
  @callback synthesize(text :: String.t(), settings :: keyword(), sink :: (binary() -> any())) ::
              {:ok, :spoken} | {:error, term()}

  @doc """
  Opens `provider`'s stage for one reply, sending `{tag, event}` to `owner`
  (PROV-2).
  """
  @spec open(module(), pid(), term(), keyword()) :: {:ok, Stream.t()} | {:error, String.t()}
  def open(provider, owner, tag, settings), do: provider.open(owner, tag, settings)

  @doc """
  Gives a stage one clause of the reply to speak (PROV-2, PROV-5).

  Clauses are spoken in the order they were given: the stage asks its vendor for
  one at a time, and only once the one before it has been spoken.
  """
  @spec say(Stream.t(), String.t()) :: :ok
  def say(stream, text), do: Stream.say(stream, text)

  @doc """
  Closes a stage: the reply is over, so the clauses already given are spoken and
  the stream ends. Nothing is emitted after them, and nothing new is asked for
  (PROV-2).
  """
  @spec close(Stream.t()) :: :ok
  def close(stream), do: Stream.close(stream)

  @doc """
  Points an open stage at another provider, model or voice (VOICE-2).

  A call's voice changes while its reply is being spoken: the clause in flight
  finishes with the provider it was asked of and the clauses after it are asked
  of this one, so nothing is asked for twice and nothing is restarted.
  """
  @spec set_voice(Stream.t(), module(), keyword()) :: :ok
  def set_voice(stream, provider, settings), do: Stream.set_voice(stream, provider, settings)

  @doc """
  Stops a stage without waiting for the clause in flight: what a cancelled reply
  does, so that nothing is left to be read later and the vendor is not billed
  for the rest of it (PIPE-6).
  """
  @spec stop(Stream.t()) :: :ok
  def stop(stream), do: Stream.stop(stream)
end
