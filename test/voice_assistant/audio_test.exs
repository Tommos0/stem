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
end
