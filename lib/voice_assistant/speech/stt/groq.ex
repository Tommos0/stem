defmodule VoiceAssistant.Speech.STT.Groq do
  @moduledoc """
  Groq's transcription API as the speech-to-text stage (PROV-7, PROV-8, PROV-9).

  The audio is uploaded as a WAV container in a multipart request, and the
  answer is the OpenAI-shaped `{"text": …}`. Groq's API transcribes a buffer
  rather than a socket, so the streaming the pipeline needs is built on
  `VoiceAssistant.Speech.STT.Stream`: the audio so far is transcribed again as
  the user speaks.

  `:plug` points the request at an in-process `Plug` instead of the network,
  which is how its request building and response parsing are tested with no key
  and no network (PROV-8, `specs/harness.md`, HARNESS-6).
  """

  @behaviour VoiceAssistant.Speech.STT

  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.STT.Stream

  @sample_rate 16_000

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      model: "whisper-large-v3-turbo",
      url: "https://api.groq.com/openai/v1/audio/transcriptions",
      api_key: nil,
      # How often the audio so far is asked about again while the user speaks,
      # and the least audio worth asking about at all.
      partial_interval_ms: 500,
      min_audio_ms: 200,
      timeout_ms: 10_000,
      plug: nil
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

  # PROV-17: what a switch asks before it takes it. A key is what a request needs
  # and all that can be settled without one of them being sent (PROV-7).
  @impl true
  def available(settings) do
    case Providers.key(:stt, settings) do
      {:ok, _key} -> :ok
      {:error, message} -> {:error, message}
    end
  end

  @impl true
  def transcribe(audio, settings) do
    request =
      [
        url: Keyword.fetch!(settings, :url),
        auth: {:bearer, Keyword.fetch!(settings, :api_key)},
        # A transcription is not worth retrying: the utterance has moved on by
        # the time a second attempt answered.
        retry: false,
        form_multipart: [
          model: Keyword.fetch!(settings, :model),
          response_format: "json",
          file: {wav(audio), filename: "audio.wav", content_type: "audio/wav"}
        ]
      ]
      |> put_plug(settings)
      |> put_proxy()

    case Req.post(request) do
      {:ok, %{status: 200, body: %{"text" => text}}} when is_binary(text) -> {:ok, text}
      {:ok, %{status: 200, body: body}} -> {:error, {:unexpected, body}}
      {:ok, %{status: status}} -> {:error, {:status, status}}
      {:error, reason} -> {:error, {:request, reason}}
    end
  end

  @doc """
  The audio in a WAV container, which is what a transcription API expects of raw
  PCM (16-bit little-endian mono, at `sample_rate`).
  """
  @spec wav(binary(), pos_integer()) :: binary()
  def wav(pcm, sample_rate \\ @sample_rate) do
    data = byte_size(pcm)

    <<
      "RIFF",
      data + 36::little-32,
      "WAVE",
      # fmt: PCM, one channel, 16 bits a sample
      "fmt ",
      16::little-32,
      1::little-16,
      1::little-16,
      sample_rate::little-32,
      sample_rate * 2::little-32,
      2::little-16,
      16::little-16,
      # data
      "data",
      data::little-32
    >> <> pcm
  end

  defp put_plug(request, settings) do
    case Keyword.get(settings, :plug) do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  # The proxy the environment names, when it names one (PROV-10): the HTTP
  # client does not read those variables itself.
  defp put_proxy(request) do
    Keyword.merge(request, Application.get_env(:voice_assistant, :req_options, []))
  end

  # LAT-9: a vendor's transcription answers in 150 to 250 ms, and 450 is that with
  # room (`specs/latency.md`).
  @impl true
  def budget, do: [stt_budget_ms: 450]
end
