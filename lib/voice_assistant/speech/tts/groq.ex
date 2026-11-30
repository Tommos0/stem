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
  sink there, so a clause is spoken while the vendor is still writing it.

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

  # What a streaming encoder writes in a chunk header for a length it does not
  # know yet: the audio is the rest of the answer.
  @unknown_length 0xFFFFFFFF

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
          |> Req.Response.get_private(:reader, new_reader(sink))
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
        reader = read(Req.Response.get_private(response, :reader, new_reader(sink)), chunk)
        response = Req.Response.put_private(response, :reader, reader)

        # A malformed answer is not worth reading to the end of (PROV-9).
        if reader.error do
          {:halt, {request, response}}
        else
          {:cont, {request, response}}
        end
      end
    end
  end

  defp new_reader(sink) do
    %{
      sink: sink,
      # Where the walk is: the twelve-byte header, the WAV's chunks, the audio
      # itself, or bytes that are all audio, or done.
      phase: :magic,
      # What has arrived and not been consumed: a header that is not whole yet,
      # or the audio of the chunk being read.
      buffer: <<>>,
      # Bytes left of the audio of a chunk that declared a length.
      remaining: :until_end,
      # Whether that length was odd, and so carries a padding byte.
      pad?: false,
      resampler: nil,
      # The first thing that was wrong with the answer, which is what the clause
      # comes back as (PROV-9).
      error: nil
    }
  end

  defp read(%{error: error} = reader, _bytes) when not is_nil(error), do: reader

  defp read(reader, bytes) do
    reader = %{reader | buffer: reader.buffer <> bytes}

    case reader.phase do
      :magic -> magic(reader)
      :chunks -> chunks(reader)
      :audio -> audio(reader)
      :raw -> feed(reader)
      # The audio of the clause is over: the rest of the answer is not read.
      :done -> %{reader | buffer: <<>>}
    end
  end

  # The header that says the answer is a WAV, or says it is not: twelve bytes settle
  # which (PROV-5).
  defp magic(%{buffer: buffer} = reader) do
    case buffer do
      <<"RIFF", _size::little-32, "WAVE", rest::binary>> ->
        chunks(%{reader | buffer: rest, phase: :chunks})

      <<_::binary-size(12), _::binary>> ->
        raw(reader)

      _bytes ->
        # Fewer than twelve bytes: it is not settled yet what the answer is.
        reader
    end
  end

  # Bytes that are not a WAV at all are raw PCM at this vendor's own rate.
  defp raw(reader), do: feed(%{reader | phase: :raw, resampler: Audio.resampler(@raw_rate)})

  # The chunks of the WAV: the format of its audio, its audio, and whatever else
  # the encoder wrote, which is passed over.
  # A chunk is read once its body is all here — a header is not consumed while
  # it may still be the only part of the chunk that has arrived — except the
  # audio, which may be as long as the answer and is read as it comes.
  defp chunks(%{buffer: buffer} = reader) do
    case buffer do
      <<"fmt ", size::little-32, rest::binary>> when byte_size(rest) >= size ->
        format(%{reader | buffer: rest}, size)

      <<_id::binary-size(4), size::little-32, rest::binary>>
      when byte_size(rest) >= size and size != @unknown_length ->
        skip(%{reader | buffer: rest}, size)

      <<"data", size::little-32, rest::binary>> ->
        audio_chunk(%{reader | buffer: rest}, size)

      _bytes ->
        reader
    end
  end

  # The rate, and the sample shape it is in. A chunk that is not PCM16 mono is
  # the malformed answer it is, said as soon as the chunk is whole rather than
  # at the end of the answer (PROV-9).
  defp format(reader, size) when byte_size(reader.buffer) < size, do: reader

  defp format(reader, size) do
    <<body::binary-size(size), rest::binary>> = reader.buffer
    fields = format_fields(body)
    reader = %{reader | buffer: pad(rest, size)}

    if fields.format in [nil, 1] and fields.channels in [nil, 1] and fields.bits in [nil, 16] do
      # The rate is the vendor's own, and the audio inside a WAV is at it.
      chunks(%{reader | resampler: Audio.resampler(fields.rate || @raw_rate)})
    else
      fail(reader, {:wav, :not_pcm16_mono})
    end
  end

  # The `data` chunk: from its header on, the bytes are audio. Its declared
  # length says where the audio ends, and `0xFFFFFFFF` is what a streaming
  # encoder writes for a length it does not know yet — the rest of the answer.
  defp audio_chunk(%{resampler: nil} = reader, _size) do
    # A `data` chunk before the `fmt ` one names no rate to bring it to the
    # transport's rate with.
    fail(reader, {:wav, :no_rate})
  end

  defp audio_chunk(reader, 0), do: fail(reader, {:wav, :no_audio})

  defp audio_chunk(reader, size) do
    remaining = if size == @unknown_length, do: :until_end, else: size

    audio(%{
      reader
      | phase: :audio,
        remaining: remaining,
        pad?: remaining != :until_end and rem(size, 2) == 1
    })
  end

  # The audio itself, as it arrives: what has arrived of it is resampled and
  # handed to the stage where it lands (PROV-12).
  defp audio(%{remaining: :until_end} = reader), do: feed(reader)

  defp audio(%{remaining: left} = reader) do
    take = min(left, byte_size(reader.buffer))
    <<bytes::binary-size(take), rest::binary>> = reader.buffer
    reader = feed(%{reader | buffer: bytes, remaining: left - take})

    if reader.remaining > 0 do
      reader
    else
      # The first `data` chunk is the answer's audio and what follows it is not:
      # the walk is over, with the padding byte an odd length carries.
      %{reader | buffer: pad(rest, left), phase: :done}
    end
  end

  # A chunk that is neither the format nor the audio: passed over.
  defp skip(reader, size) when byte_size(reader.buffer) < size, do: reader

  defp skip(reader, size) do
    <<_body::binary-size(size), rest::binary>> = reader.buffer
    chunks(%{reader | buffer: pad(rest, size)})
  end

  # What has arrived of the audio, resampled: what the filter settles from it is
  # the stage's as it is settled (PROV-12).
  defp feed(%{resampler: nil} = reader), do: fail(reader, {:wav, :no_rate})

  defp feed(reader) do
    {resampler, pcm} = Audio.push(reader.resampler, reader.buffer)
    if pcm != <<>>, do: reader.sink.(pcm)
    %{reader | resampler: resampler, buffer: <<>>}
  end

  defp fail(reader, reason), do: %{reader | error: reader.error || reason}

  # The answer is over: the rest of the audio, once the filter has read the
  # silence that surrounds a clip.
  defp finish(%{error: error}) when not is_nil(error), do: {:error, error}

  # Fewer than twelve bytes ever arrived: the answer never had the header a WAV
  # has, so what arrived is raw PCM at the vendor's own rate — and no bytes at
  # all is an answer with no audio in it.
  defp finish(%{phase: :magic, buffer: <<>>}), do: {:error, {:wav, :no_audio}}
  defp finish(%{phase: :magic} = reader), do: reader |> raw() |> spoken()

  # No `data` chunk: there is no audio in this answer.
  defp finish(%{phase: :chunks}), do: {:error, {:wav, :no_audio}}

  defp finish(reader), do: spoken(reader)

  defp spoken(reader) do
    pcm = Audio.finish(reader.resampler)
    if pcm != <<>>, do: reader.sink.(pcm)
    {:ok, :spoken}
  end

  ## the WAV

  # What a `fmt ` chunk says: the format of the audio, its channels, its rate and
  # its sample size. A body that is not that shape says none of it.
  defp format_fields(
         <<format::little-16, channels::little-16, rate::little-32, _byte_rate::little-32,
           _align::little-16, bits::little-16, _::binary>>
       ) do
    %{format: format, channels: channels, bits: bits, rate: rate}
  end

  defp format_fields(_body), do: %{format: nil, channels: nil, bits: nil, rate: nil}

  # What follows a chunk's body, with the padding byte a chunk of odd length
  # carries.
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
