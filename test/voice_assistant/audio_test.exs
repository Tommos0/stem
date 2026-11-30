defmodule VoiceAssistant.AudioTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Audio
  alias VoiceAssistant.TestAudio

  test "silence has no level" do
    assert Audio.rms(TestAudio.silence(20)) == 0.0
  end

  test "an empty frame has no level" do
    assert Audio.rms(<<>>) == 0.0
  end

  test "a full-scale tone is about 0.707" do
    assert_in_delta Audio.rms(TestAudio.tone(20, 32_767)), 0.707, 0.01
  end

  test "a frame is one sample of every 0.05 ms" do
    assert Audio.frame_bytes(16_000, 20) == 640
    assert Audio.frame_bytes(16_000, 100) == 3200
  end

  test "frames/3 cuts into fixed frames and keeps the rest" do
    frames = Audio.frames(TestAudio.tone(70), 16_000, 20)

    assert length(frames) == 4
    assert Enum.map(frames, &byte_size/1) == [640, 640, 640, 320]
  end

  # XPORT-3: the rate the transport writes is the rate everything reaching it is
  # at, and a vendor's answer is brought there before the pipeline sees it.
  test "a clip already at the transport's rate is left alone" do
    pcm = TestAudio.tone(20)

    assert Audio.to_transport(pcm, 16_000) == pcm
    assert Audio.to_transport(<<>>, 24_000) == <<>>
  end

  # A speech vendor answers at 24 kHz: three of its samples to two of ours.
  test "a 24 kHz clip comes back at 16 kHz, a second of it for a second of it" do
    clip = tone(1_000, 24_000, 1_000)
    pcm = Audio.to_transport(clip, 24_000)

    assert byte_size(pcm) == 32_000
    assert_in_delta Audio.rms(pcm), Audio.rms(clip), 0.03
    # It is a resample and not a decimation: the tone is where it was, and not
    # folded down into a buzz over the voice.
    assert_in_delta crossings(pcm), 2_000, 4
  end

  test "a 48 kHz clip comes back at 16 kHz too, from the rate it is given" do
    clip = tone(1_000, 48_000, 1_000)

    assert byte_size(Audio.to_transport(clip, 48_000)) == 32_000
  end

  # A vendor writes the audio of a clause as it goes, so it arrives in stretches
  # of whatever size its writer happened to flush (PROV-12). The stretches are
  # the same bytes as the clip resampled at once, and where they fall does not
  # change a byte of them.
  test "resampling a clip as it arrives gives that clip's own resample (PROV-12)" do
    for {rate, ms} <- [{24_000, 1_000}, {48_000, 250}, {22_050, 400}] do
      clip = tone(ms, rate, 1_000)
      whole = Audio.to_transport(clip, rate)

      for size <- [1, 2, 3, 7, 20, 1_024, 10_000, byte_size(clip)] do
        assert stream(clip, rate, size) == whole,
               "#{rate} Hz fed #{size} bytes at a time"
      end
    end
  end

  test "a clip at the transport's rate streams through unchanged (PROV-12)" do
    clip = tone(20, 16_000, 1_000)

    assert stream(clip, 16_000, 7) == clip
  end

  # The clip fed to the streaming resampler in stretches, and read back out: the
  # audio of every `push/2` and then what `finish/1` has left over.
  defp stream(clip, rate, size) do
    clip
    |> :binary.bin_to_list()
    |> Enum.chunk_every(size)
    |> Enum.map(&:binary.list_to_bin/1)
    |> Enum.reduce({<<>>, Audio.resampler(rate)}, fn part, {pcm, resampler} ->
      {resampler, pushed} = Audio.push(resampler, part)
      {pcm <> pushed, resampler}
    end)
    |> then(fn {pcm, resampler} -> pcm <> Audio.finish(resampler) end)
  end

  # A tone at whatever rate a vendor answered at, at whole scale.
  defp tone(ms, rate, freq) do
    count = div(rate * ms, 1000)

    for n <- 0..(count - 1), into: <<>> do
      <<round(9_000 * :math.sin(2 * :math.pi() * freq * n / rate))::signed-little-16>>
    end
  end

  # How many times a clip crosses zero: a tone crosses it twice per cycle, so a
  # 1 kHz tone crosses it 2 000 times a second.
  defp crossings(pcm) do
    pcm
    |> then(fn pcm -> for <<sample::signed-little-16 <- pcm>>, do: sample end)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn [a, b] -> a < 0 != b < 0 end)
  end
end
