defmodule VoiceAssistant.Speech.TTS.Groq do
  @moduledoc """
  Groq's speech endpoint as the synthesis stage (PROV-5, PROV-7 to PROV-10,
  PROV-12).

  It is the OpenAI shape: `POST {url}/audio/speech` with the model, the voice
  and the clause as JSON, answered with audio bytes rather than JSON. The answer
  is a WAV at the vendor's own rate — 24 kHz for every voice of this model — so
  the rate is read out of the header and the PCM inside it is resampled to the
  transport's 16 kHz (`specs/transport.md`, XPORT-3) before the stage ever sees
  it. An answer that is not a WAV is taken to be raw PCM at that same rate, and
  an answer whose content type is not audio at all is the malformed answer it is
  (PROV-9).

  The answer is read as it arrives (PROV-12): each stretch the vendor writes is
  parsed for what it settles — the header, the WAV's own chunks, and then the
  audio — and the audio is resampled where it lands and handed to the stage's
  sink there, so a clause is spoken while the vendor is still writing it. The
  walk itself is `VoiceAssistant.Speech.TTS.WAV`, which the local voice of
  `specs/piper.md` reads its answers with too (PIPER-4).

  `:plug` points the request at an in-process `Plug` instead of the network,
  which is how its request building and response parsing are tested with no key
  and no network (PROV-8, `specs/harness.md`, HARNESS-6).
  """

  @behaviour VoiceAssistant.Speech.TTS

  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.TTS.Stream
  alias VoiceAssistant.Speech.TTS.WAV

  # An answer that is not a WAV carries no rate of its own, and this vendor's
  # own rate is what its WAVs are at, so that is what raw bytes are taken to be.
  @raw_rate 24_000

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      model: "canopylabs/orpheus-v1-english",
      voice: "autumn",
      url: "https://api.groq.com/openai/v1",
      api_key: nil,
      # How the clause's audio is cut up on the way out: the transport's own
      # framing, so a frame is written to the socket as it is (XPORT-2).
      chunk_ms: 20,
      timeout_ms: 10_000,
      plug: nil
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

  @impl true
  def synthesize(text, settings, sink) do
    request =
      [
        url: endpoint(settings),
        auth: {:bearer, Keyword.fetch!(settings, :api_key)},
        json: %{
          model: Keyword.fetch!(settings, :model),
          input: text,
          voice: Keyword.fetch!(settings, :voice),
          response_format: "wav"
        },
        # The answer is audio and not JSON, and a clause is not worth retrying:
        # the reply has moved on by the time a second attempt answered.
        decode_body: false,
        retry: false,
        # The body of the answer as it is written and not as it is finished: a
        # clause's audio is the stage's before the vendor's answer is complete
        # (PROV-12).
        into: reader(sink)
      ]
      |> put_plug(settings)
      |> put_proxy()

    case Req.post(request) do
      {:ok, %{status: 200, headers: headers} = response} ->
        with :ok <- audio?(headers) do
          response
          |> Req.Response.get_private(:reader, WAV.new(sink, @raw_rate))
          |> finish()
        end

      {:ok, %{status: status}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, {:request, reason}}
    end
  end

  ## the answer, as it is read

  # The callback the body of an answer arrives through, one stretch at a time
  # (PROV-12). What has been read so far is kept on the response, because the
  # callback is handed one stretch at a time and has nowhere else to keep it.
  defp reader(sink) do
    fn {:data, chunk}, {request, response} ->
      # An answer that is not a 200, or that is not audio at all, carries no
      # clause's audio whatever its content type says (PROV-9).
      if response.status != 200 or audio?(response.headers) != :ok do
        {:halt, {request, response}}
      else
        reader =
          WAV.push(Req.Response.get_private(response, :reader, WAV.new(sink, @raw_rate)), chunk)

        response = Req.Response.put_private(response, :reader, reader)

        # A malformed answer is not worth reading to the end of (PROV-9).
        if WAV.error(reader) do
          {:halt, {request, response}}
        else
          {:cont, {request, response}}
        end
      end
    end
  end

  # The answer is over: what the WAV reader has settled and not yet handed
  # over, and whether the clause was spoken (PROV-12).
  defp finish(reader), do: WAV.finish(reader)

  ## the request

  defp endpoint(settings) do
    settings |> Keyword.fetch!(:url) |> String.trim_trailing("/") |> Kernel.<>("/audio/speech")
  end

  # An answer that is not audio is not a clause that can be spoken, whatever it
  # says about itself (PROV-9).
  defp audio?(headers) do
    case content_type(headers) do
      "audio/" <> _ -> :ok
      type -> {:error, {:content_type, type}}
    end
  end

  # Req hands its answer back with the headers as a map of lists; a plain list
  # of tuples is read the same way, because that is what a `Plug` and many
  # clients use.
  defp content_type(headers) do
    headers
    |> Enum.find_value(fn
      {"content-type", value} -> value
      _other -> nil
    end)
    |> case do
      nil -> nil
      [value | _] -> value
      value -> value
    end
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
    Keyword.merge(request, Providers.req_options())
  end

  # LAT-9: a vendor's first frame is about 260 ms and it answers the clause in
  # chunks after computing it, so what a clause costs the path is that first
  # frame; 300 is it with room (`specs/latency.md`).
  @impl true
  def budget, do: [tts_budget_ms: 300]
end
