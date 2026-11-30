defmodule VoiceAssistant.FakeTTS do
  @moduledoc false
  # A synthesis provider the tests drive (PROV-2, PROV-5, PROV-9, PROV-12). What
  # it answers is its settings, so one module covers audio that arrives in
  # pieces, a clause it fails to speak, one that raises and one that never
  # answers — the failure modes a real provider has, without a network
  # (HARNESS-5).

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

  # `:reply` is `fun(text, settings, sink)`; without one the clause is spoken as
  # `:audio`, handed over in `:parts` stretches — one by default, so that a
  # clause's own audio is visible in a test, and more than one is a vendor
  # writing it as it goes (PROV-12).
  @impl true
  def synthesize(text, settings, sink) do
    case Keyword.get(settings, :reply) do
      nil -> speak(Keyword.get(settings, :audio, TestAudio.tone(100)), settings, sink)
      reply -> reply.(text, settings, sink)
    end
  end

  @doc """
  Speaks `pcm` through `sink` in `:parts` stretches, as a vendor writes it
  (PROV-12).
  """
  def speak(pcm, settings, sink) do
    size =
      case Keyword.get(settings, :parts, 1) do
        parts when is_integer(parts) and parts > 1 -> max(div(byte_size(pcm), parts), 2)
        _one -> byte_size(pcm)
      end

    pcm |> chunks(size) |> Enum.each(sink)
    {:ok, :spoken}
  end

  defp chunks(<<>>, _size), do: []

  defp chunks(pcm, size) do
    case pcm do
      <<part::binary-size(size), rest::binary>> -> [part | chunks(rest, size)]
      part -> [part]
    end
  end
end
