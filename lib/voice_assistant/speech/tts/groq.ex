defmodule VoiceAssistant.Speech.TTS.Groq do
  @moduledoc """
  Groq's speech endpoint as the synthesis stage (PROV-5, PROV-7 to PROV-10).

  It is the OpenAI shape: `POST {url}/audio/speech` with the model, the voice
  and the clause as JSON, answered with audio bytes rather than JSON. The answer
  is a WAV at the vendor's own rate — 24 kHz for every voice of this model — so
  the rate is read out of the header and the PCM inside it is resampled to the
  transport's 16 kHz (`specs/transport.md`, XPORT-3) before the stage ever sees
  it. An answer that is not a WAV is taken to be raw PCM at that same rate, and
  an answer whose content type is not audio at all is the malformed answer it is
  (PROV-9).

  `:plug` points the request at an in-process `Plug` instead of the network,
  which is how its request building and response parsing are tested with no key
  and no network (PROV-8, `specs/harness.md`, HARNESS-6).
  """

  @behaviour VoiceAssistant.Speech.TTS

  alias VoiceAssistant.Audio
  alias VoiceAssistant.Providers
  alias VoiceAssistant.Speech.TTS.Stream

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
  def synthesize(text, settings) do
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
        retry: false
      ]
      |> put_plug(settings)
      |> put_proxy()

    case Req.post(request) do
      {:ok, %{status: 200, headers: headers, body: body}} when is_binary(body) ->
        with :ok <- audio?(headers),
             {:ok, pcm, rate} <- pcm(body) do
          {:ok, Audio.to_transport(pcm, rate)}
        end

      {:ok, %{status: 200, body: body}} ->
        {:error, {:unexpected, body}}

      {:ok, %{status: status}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, {:request, reason}}
    end
  end

  @doc """
  The PCM16 mono of a speech answer, and the rate it is at (PROV-5, PROV-9).

  A `RIFF`/`WAVE` answer is walked chunk by chunk: the rate comes from its
  `fmt ` chunk rather than from a number assumed here, and the audio is its
  `data` chunk — which is not always the chunk after `fmt `, and whose declared
  length is not always one the answer can honour, because a streaming encoder
  writes `0xFFFFFFFF` for a length it does not know yet. An answer with no
  `RIFF` magic at all is raw PCM at the vendor's own rate. A `fmt ` chunk that
  is not PCM16 mono is the malformed answer it is.
  """
  @spec pcm(binary()) :: {:ok, binary(), pos_integer()} | {:error, term()}
  def pcm(<<"RIFF", _size::little-32, "WAVE", chunks::binary>>) do
    header = walk(chunks, %{format: nil, channels: nil, bits: nil, rate: nil, data: <<>>})

    cond do
      header.data == <<>> ->
        {:error, {:wav, :no_audio}}

      header.format in [nil, 1] and header.channels in [nil, 1] and header.bits in [nil, 16] ->
        {:ok, header.data, header.rate || @raw_rate}

      true ->
        {:error, {:wav, :not_pcm16_mono}}
    end
  end

  def pcm(<<>>), do: {:error, {:wav, :no_audio}}
  def pcm(raw), do: {:ok, raw, @raw_rate}

  ## the WAV

  # The chunks of a WAV after its twelve-byte header, folded into what they say:
  # the format of the audio and the audio itself. A chunk whose declared length
  # the answer cannot honour ends the walk — there is nothing after it to read.
  defp walk(<<>>, header), do: header

  defp walk(<<"fmt ", size::little-32, rest::binary>>, header) do
    case take(rest, size) do
      {:ok, body, rest} -> walk(rest, Map.merge(header, format(body)))
      :short -> header
    end
  end

  defp walk(<<"data", size::little-32, rest::binary>>, header) do
    case take(rest, size) do
      {:ok, body, _rest} -> %{header | data: body}
      :short -> %{header | data: rest}
    end
  end

  defp walk(<<_id::binary-size(4), size::little-32, rest::binary>>, header) do
    case take(rest, size) do
      {:ok, _body, rest} -> walk(rest, header)
      :short -> header
    end
  end

  defp walk(_bytes, header), do: header

  defp format(
         <<format::little-16, channels::little-16, rate::little-32, _byte_rate::little-32,
           _align::little-16, bits::little-16, _::binary>>
       ) do
    %{format: format, channels: channels, bits: bits, rate: rate}
  end

  defp format(_body), do: %{}

  # A chunk's body and what follows it, with the padding byte a chunk of odd
  # length carries.
  defp take(bytes, size) do
    case bytes do
      <<body::binary-size(size), rest::binary>> ->
        {:ok, body, pad(rest, size)}

      _ ->
        :short
    end
  end

  defp pad(rest, size) when rem(size, 2) == 1 and rest != <<>> do
    binary_part(rest, 1, byte_size(rest) - 1)
  end

  defp pad(rest, _size), do: rest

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
end
