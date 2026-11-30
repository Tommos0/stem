defmodule VoiceAssistant.Speech.TTS.WAV do
  @moduledoc """
  The WAV a synthesis vendor answers with, read as it arrives (PROV-5, PROV-9,
  PROV-12).

  Both HTTP synthesis providers are answered with audio bytes rather than JSON,
  and they read it the same way: walk the chunks after the twelve-byte header,
  take the shape of the audio from `fmt `, and hand the audio itself to the
  stage's sink where it lands — one stretch of bytes in, whatever has become
  whole of it out. The rate is the answer's own, so a vendor's 24 kHz and a local
  voice's 22.05 kHz are read the same way and resampled to the transport's 16 kHz
  (XPORT-3).

  What the walk has to tolerate is what encoders actually write: the audio is not
  always the chunk after `fmt ` (a streaming encoder puts a `LIST` of what wrote
  it in between), a declared length is not always one the answer has yet
  (`0xFFFFFFFF` is what such an encoder writes for a length it does not know),
  and — most easily got wrong — a `data` chunk that *does* declare its length is
  still the audio: a chunk header of a real length is a length to read, not a
  chunk to step over. An encoder that streams understates nothing and an encoder
  that writes a file at the end knows its own length, and both are a clause's
  audio.

  `default_rate` is the rate a caller takes an answer to be at when the answer
  names none — a vendor's own rate, for a vendor whose WAVs are all at one. A
  caller with no such rate passes nil, and then an answer that is not a WAV at
  all, or one that names no rate, is the malformed answer it is rather than audio
  at a rate assumed here.
  """

  alias VoiceAssistant.Audio

  @type sink :: (binary() -> any())
  @type reader :: map()
  @type error :: {:wav, :not_riff | :no_audio | :not_pcm16_mono | :no_rate}

  @unknown_length 0xFFFFFFFF

  @doc """
  A reader that hands what it settles to `sink`, for answers that are at
  `default_rate` when they name no rate of their own (`nil`: they must name one).
  """
  @spec new(sink(), pos_integer() | nil) :: reader()
  def new(sink, default_rate) do
    %{
      sink: sink,
      # What an answer that names no rate is taken to be at (PROV-5).
      default_rate: default_rate,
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

  @doc """
  Takes the next stretch of the answer, handing the stage what has become whole
  of it (PROV-12).

  A reader that has already failed reads nothing more of the answer.
  """
  @spec push(reader(), binary()) :: reader()
  def push(%{error: error} = reader, _bytes) when not is_nil(error), do: reader

  def push(reader, bytes) do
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

  @doc "The first thing that was wrong with the answer, or nil (PROV-9)."
  @spec error(reader()) :: term() | nil
  def error(reader), do: reader.error

  @doc """
  The answer is over: the rest of the audio, once the filter has read the silence
  that surrounds a clip, and whether the clause was spoken (PROV-12).
  """
  @spec finish(reader()) :: {:ok, :spoken} | {:error, term()}
  def finish(%{error: error}) when not is_nil(error), do: {:error, error}

  # Fewer than twelve bytes ever arrived: the answer never had the header a WAV
  # has, so it is whatever the caller takes such an answer to be — a vendor's own
  # bytes at its own rate, or no answer at all.
  def finish(%{phase: :magic, buffer: <<>>}), do: {:error, {:wav, :no_audio}}

  def finish(%{phase: :magic, default_rate: nil}), do: {:error, {:wav, :not_riff}}
  def finish(%{phase: :magic} = reader), do: reader |> raw() |> spoken()

  # No `data` chunk: there is no audio in this answer.
  def finish(%{phase: :chunks}), do: {:error, {:wav, :no_audio}}

  def finish(reader), do: spoken(reader)

  ## the walk

  # The header that says the answer is a WAV, or says it is not: twelve bytes
  # settle which (PROV-5).
  defp magic(%{buffer: buffer} = reader) do
    case buffer do
      <<"RIFF", _size::little-32, "WAVE", rest::binary>> ->
        chunks(%{reader | buffer: rest, phase: :chunks})

      <<_::binary-size(12), _::binary>> when reader.default_rate != nil ->
        raw(reader)

      <<_::binary-size(12), _::binary>> ->
        fail(reader, {:wav, :not_riff})

      _bytes ->
        # Fewer than twelve bytes: it is not settled yet what the answer is.
        reader
    end
  end

  # Bytes that are not a WAV at all are raw PCM at the caller's own rate.
  defp raw(%{default_rate: rate} = reader) do
    feed(%{reader | phase: :raw, resampler: Audio.resampler(rate)})
  end

  # The chunks of the WAV: the shape of its audio, its audio, and whatever else
  # the encoder wrote, which is passed over.
  # A chunk is read once its body is all here — a header is not consumed while it
  # may still be the only part of the chunk that has arrived — except the audio,
  # which may be as long as the answer and is read as it comes. The audio's own
  # header is matched before the ones that are stepped over, whatever length it
  # declares: a `data` chunk of a known length is a length to read and not a
  # chunk to skip (PROV-9).
  defp chunks(%{buffer: buffer} = reader) do
    case buffer do
      <<"fmt ", size::little-32, rest::binary>> when byte_size(rest) >= size ->
        format(%{reader | buffer: rest}, size)

      <<"data", size::little-32, rest::binary>> ->
        audio_chunk(%{reader | buffer: rest}, size)

      <<_id::binary-size(4), size::little-32, rest::binary>>
      when byte_size(rest) >= size and size != @unknown_length ->
        skip(%{reader | buffer: rest}, size)

      _bytes ->
        reader
    end
  end

  # The rate, and the sample shape it is in. A chunk that is not PCM16 mono is
  # the malformed answer it is, said as soon as the chunk is whole rather than at
  # the end of the answer (PROV-9).
  defp format(reader, size) when byte_size(reader.buffer) < size, do: reader

  defp format(reader, size) do
    <<body::binary-size(size), rest::binary>> = reader.buffer
    fields = format_fields(body)
    reader = %{reader | buffer: pad(rest, size)}

    if fields.format in [nil, 1] and fields.channels in [nil, 1] and fields.bits in [nil, 16] do
      case fields.rate || reader.default_rate do
        nil ->
          # A WAV that names no rate, read by a caller with no rate of its own:
          # there is nothing to bring its audio to the transport's rate with.
          fail(reader, {:wav, :no_rate})

        rate ->
          chunks(%{reader | resampler: Audio.resampler(rate)})
      end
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

  # A chunk that is neither the shape of the audio nor the audio: passed over.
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

  defp spoken(reader) do
    pcm = Audio.finish(reader.resampler)
    if pcm != <<>>, do: reader.sink.(pcm)
    {:ok, :spoken}
  end

  defp fail(reader, reason), do: %{reader | error: reader.error || reason}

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
end
