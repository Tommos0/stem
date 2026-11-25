defmodule VoiceAssistant.FakeTTS do
  @moduledoc false
  # A synthesis provider the tests drive (PROV-2, PROV-5, PROV-9). What it
  # answers is its settings, so one module covers audio that arrives in pieces, a
  # clause it fails to speak, one that raises and one that never answers — the
  # failure modes a real provider has, without a network (HARNESS-5).

  @behaviour VoiceAssistant.Speech.TTS

  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.TTS.Stream
  alias VoiceAssistant.TestAudio

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      api_key: "test-key",
      # 100 ms of audio at the transport's rate, which the stage emits in its
      # own 20 ms frames.
      audio: TestAudio.tone(100),
      chunk_ms: 20,
      timeout_ms: 300
    ]
  end

  @impl true
  def open(owner, tag, settings) do
    case Providers.key(:tts, settings) do
      {:ok, key} ->
        Stream.start_link(__MODULE__, owner, tag, Keyword.put(settings, :api_key, key))

      {:error, message} ->
        {:error, message}
    end
  end

  # `:reply` is `fun(text, settings)`; without one the clause is spoken as
  # `:audio`, which is what makes a clause's own audio visible in a test.
  @impl true
  def synthesize(text, settings) do
    case Keyword.get(settings, :reply) do
      nil -> {:ok, Keyword.get(settings, :audio, TestAudio.tone(100))}
      reply -> reply.(text, settings)
    end
  end
end
