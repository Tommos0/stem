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

  @doc """
  Silence the length of `frame`, which is what a frame the call knows is its own
  playout becomes for the detector (`specs/turn-taking.md`, TURN-16): the timing
  it carried is kept, and its audio is dropped.
  """
  @spec muted(binary()) :: binary()
  def muted(frame) when is_binary(frame),
    do: :binary.copy(<<0::signed-little-16>>, div(byte_size(frame), 2))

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

  @type t :: map()

  @doc """
  A resampler for audio that arrives in stretches instead of as one clip
  (`specs/providers.md`, PROV-12).

  `push/2` takes the PCM of a vendor's own rate as the vendor writes it and
  answers with as much of the transport's rate as the filter can settle from
  what has arrived; `finish/1` answers with the rest, once the answer is over.
  The bytes are the ones `to_transport/2` gives for the same clip read at once —
  the same filter, the same arithmetic, in the same order — and they do not
  depend on where the stretches fall, which is what lets a clause be spoken
  while the vendor is still writing it.
  """
  @spec resampler(pos_integer()) :: t()
  def resampler(@transport_rate) do
    # The transport's own rate needs no filter: it passes through.
    %{
      up: 1,
      down: 1,
      phases: {[{0, 1.0}]},
      half: 0,
      k: 0,
      count: 0,
      first: 0,
      buffer: <<>>,
      held: <<>>
    }
  end

  def resampler(from_rate) when is_integer(from_rate) and from_rate > 0 do
    divisor = Integer.gcd(from_rate, @transport_rate)
    down = div(@transport_rate, divisor)
    half = max(4, round(from_rate * 0.00035))

    %{
      up: div(from_rate, divisor),
      down: down,
      phases: phases(from_rate, down),
      half: half,
      # The output sample the next `push/2` settles, and how many input samples
      # have arrived. Output sample `k` sits at input position `k * up / down`
      # and is settled once the window around it — `half` samples either side —
      # is inside what has arrived.
      k: 0,
      count: 0,
      # The buffer holds the input samples still readable, and its first sample
      # is input sample `first`; ahead of them are `half` samples of silence,
      # which is what a filter beside the start of a clip reads.
      first: -half,
      buffer: silence(half),
      # A byte that had no second byte yet, from the stretch before this one.
      held: <<>>
    }
  end

  @doc """
  A stretch of the vendor's answer, answered with as much of the transport's
  rate as it settles (PROV-12).
  """
  @spec push(t(), binary()) :: {t(), binary()}
  def push(resampler, pcm) when is_binary(pcm) do
    # A sample is two bytes and a stretch can end between them: a byte with no
    # second byte yet is held for the next stretch.
    bytes = resampler.held <> pcm
    whole = div(byte_size(bytes), 2) * 2
    <<samples::binary-size(whole), held::binary>> = bytes

    resampler = %{
      resampler
      | buffer: resampler.buffer <> samples,
        held: held,
        count: resampler.count + div(whole, 2)
    }

    settle(resampler, false)
  end

  @doc """
  The end of the vendor's answer: the rest of the transport's rate, once the
  filter has read past the end of the clip — silence, which is what surrounds a
  clip that is filtered (PROV-12).
  """
  @spec finish(t()) :: binary()
  def finish(resampler) do
    resampler = %{resampler | buffer: resampler.buffer <> silence(resampler.half)}
    {_resampler, out} = settle(resampler, true)
    out
  end

  # Every output sample the filter can answer from what has arrived, up to the
  # number of them the whole clip would give. `ended?` says the answer is over:
  # then the window only needs its early half, because what follows the clip is
  # the silence `finish/1` appended.
  defp settle(resampler, ended?) do
    emit(resampler, div(resampler.count * resampler.down, resampler.up), ended?, [])
  end

  defp emit(resampler, limit, ended?, out) do
    at = div(resampler.k * resampler.up, resampler.down)

    cond do
      resampler.k >= limit ->
        {discard(resampler), out |> Enum.reverse() |> IO.iodata_to_binary()}

      not ended? and at + resampler.half > resampler.count - 1 ->
        {discard(resampler), out |> Enum.reverse() |> IO.iodata_to_binary()}

      true ->
        sample = value(resampler)

        emit(
          %{resampler | k: resampler.k + 1},
          limit,
          ended?,
          [<<sample::signed-little-16>> | out]
        )
    end
  end

  # One output sample: the filter's weights for the fractional position it falls
  # on, read over the input samples around it — the sum `to_transport/2` takes
  # for the same sample, in the same order, so the two agree byte for byte.
  defp value(resampler) do
    position = resampler.k * resampler.up
    weights = elem(resampler.phases, rem(position, resampler.down))
    window = window(resampler, div(position, resampler.down))

    Enum.reduce(weights, 0.0, fn {tap, weight}, sum ->
      sum + read(window, resampler.half - tap) * weight
    end)
    |> clamp()
  end

  # The samples one output sample reads: `half` of them either side of it.
  defp window(resampler, at) do
    from = at - resampler.half
    binary_part(resampler.buffer, (from - resampler.first) * 2, (2 * resampler.half + 1) * 2)
  end

  defp read(window, index) do
    <<sample::signed-little-16>> = binary_part(window, index * 2, 2)
    sample * 1.0
  end

  # The samples no output sample will read again are dropped, so that the buffer
  # of a long clause does not grow with it.
  defp discard(resampler) do
    keep = max(resampler.first, div(resampler.k * resampler.up, resampler.down) - resampler.half)
    dropped = keep - resampler.first

    if dropped == 0 do
      resampler
    else
      kept = binary_part(resampler.buffer, dropped * 2, byte_size(resampler.buffer) - dropped * 2)
      %{resampler | first: keep, buffer: kept}
    end
  end

  defp silence(samples), do: :binary.copy(<<0, 0>>, samples)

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
