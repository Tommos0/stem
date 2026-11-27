defmodule VoiceAssistant.Audio do
  @moduledoc """
  PCM16 little-endian mono helpers (XPORT-2).

  The one format the call path knows: signed 16-bit samples, one channel, at
  `:sample_rate` (16 kHz). Nothing here decodes or encodes a container.
  """

  @doc "The root-mean-square level of a frame, 0.0 to 1.0."
  @spec rms(binary()) :: float()
  def rms(frame) when is_binary(frame) do
    case byte_size(frame) do
      0 ->
        0.0

      bytes ->
        sum =
          for <<sample::signed-little-16 <- frame>>, reduce: 0 do
            acc -> acc + sample * sample
          end

        :math.sqrt(sum / (bytes / 2)) / 32_768
    end
  end

  @doc """
  The loudest sample in a frame or in a stretch of audio, 0.0 to 1.0
  (`specs/lab.md`, LAB-13).

  Where `rms/1` is the level a detector's threshold is read against, this is how
  a clipping microphone is told from a very quiet one: a level says how loud the
  audio was on average, and a peak says how close it came to the end of its
  range — and a recogniser fails differently at one end than at the other.
  """
  @spec peak(binary()) :: float()
  def peak(audio) when is_binary(audio) do
    loudest =
      for <<sample::signed-little-16 <- audio>>, reduce: 0 do
        acc -> max(acc, abs(sample))
      end

    loudest / 32_768
  end

  @doc "How many bytes one frame of `ms` holds."
  def frame_bytes(sample_rate, ms), do: div(sample_rate * ms, 1000) * 2

  @doc "Cuts PCM into frames of `ms`, the last one short."
  def frames(pcm, sample_rate, ms) do
    pcm
    |> :binary.bin_to_list()
    |> Enum.chunk_every(frame_bytes(sample_rate, ms))
    |> Enum.map(&:binary.list_to_bin/1)
  end

  @transport_rate 16_000

  @doc """
  PCM16 mono resampled to the rate the transport writes (`specs/transport.md`,
  XPORT-3), which is what every vendor's answer is brought to before the
  pipeline sees it.

  It is a low-pass and a fractional read, and not a decimation: dropping every
  third sample of a 24 kHz answer folds everything above 8 kHz down into the
  speech band, which is heard as a loud metal buzz over the voice and not as a
  subtle loss (`docs/agents/voice.md`). The filter is a sinc low-pass at 0.95 of
  the new Nyquist, windowed with a Hamming window over a fraction of a
  millisecond either side, evaluated at the fractional position each output
  sample falls on — so the samples that are kept are the low-passed signal read
  where they are, and not the input read where it happens to land.
  """
  @spec to_transport(binary(), pos_integer()) :: binary()
  def to_transport(pcm, @transport_rate), do: pcm
  def to_transport(<<>>, _from_rate), do: <<>>

  def to_transport(pcm, from_rate)
      when is_binary(pcm) and is_integer(from_rate) and from_rate > 0 do
    samples = List.to_tuple(for <<sample::signed-little-16 <- pcm>>, do: sample)
    count = tuple_size(samples)

    # The ratio as a fraction: an output sample `k` sits at input position
    # `k * up / down`, and the whole part of that is a sample and the rest is
    # which of the `down` phases of the filter it is read with.
    divisor = Integer.gcd(from_rate, @transport_rate)
    up = div(from_rate, divisor)
    down = div(@transport_rate, divisor)
    out = div(count * down, up)
    phases = phases(from_rate, down)

    for k <- 0..(out - 1)//1, into: <<>> do
      position = k * up
      weights = elem(phases, rem(position, down))
      <<clamp(dot(samples, count, div(position, down), weights))::signed-little-16>>
    end
  end

  # One set of filter weights per fractional position an output sample can fall
  # on, each normalized so that it passes a level through untouched. The cutoff
  # is just inside the new Nyquist — 8 kHz at the transport's rate — because
  # what is above it has nowhere to go but back into the band.
  defp phases(from_rate, down) do
    cutoff = 0.95 * min(@transport_rate / 2, from_rate / 2)
    half = max(4, round(from_rate * 0.00035))

    for phase <- 0..(down - 1) do
      offset = phase / down
      taps = for tap <- -half..half, do: {tap, kernel(tap + offset, cutoff, from_rate, half)}
      total = taps |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      for {tap, weight} <- taps, do: {tap, weight / total}
    end
    |> List.to_tuple()
  end

  defp kernel(t, cutoff, rate, half) do
    c = cutoff / rate
    2 * c * sinc(2 * c * t) * (0.54 + 0.46 * :math.cos(:math.pi() * t / half))
  end

  defp sinc(x) when abs(x) < 1.0e-9, do: 1.0
  defp sinc(x), do: :math.sin(:math.pi() * x) / (:math.pi() * x)

  defp dot(samples, count, at, weights) do
    Enum.reduce(weights, 0.0, fn {tap, weight}, sum ->
      sum + sample(samples, count, at - tap) * weight
    end)
  end

  # Beside the ends of the clip the filter reads silence, which is what a
  # filtered clip is surrounded by.
  defp sample(samples, count, index) when index >= 0 and index < count,
    do: elem(samples, index) * 1.0

  defp sample(_samples, _count, _index), do: 0.0

  # A windowed sinc rings a little beside a transient, and a sample has no room
  # above full scale.
  defp clamp(value), do: value |> round() |> min(32_767) |> max(-32_768)
end
