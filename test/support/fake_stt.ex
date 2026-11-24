defmodule VoiceAssistant.FakeSTT do
  @moduledoc false
  # A speech-to-text provider the tests drive (PROV-2, PROV-3, PROV-9). It asks
  # its settings what to answer, so one module covers a hypothesis that rolls
  # forward, one that fails, one that raises and one that never answers — the
  # failure modes a real provider has, without a network (HARNESS-5).

  @behaviour VoiceAssistant.Speech.STT

  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.STT.Stream

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      api_key: "test-key",
      # Short, so a test waits milliseconds rather than half a second.
      partial_interval_ms: 30,
      min_audio_ms: 20,
      timeout_ms: 300
    ]
  end

  @impl true
  def open(owner, tag, settings) do
    case Providers.key(:stt, settings) do
      {:ok, key} ->
        Stream.start_link(__MODULE__, owner, tag, Keyword.put(settings, :api_key, key))

      {:error, message} ->
        {:error, message}
    end
  end

  # `:reply` is `fun(audio, settings)`; without one the hypothesis is the audio's
  # own size, which is what makes a rolling hypothesis visible in a test.
  @impl true
  def transcribe(audio, settings) do
    case Keyword.get(settings, :reply) do
      nil -> {:ok, "heard #{byte_size(audio)} bytes"}
      reply -> reply.(audio, settings)
    end
  end
end
