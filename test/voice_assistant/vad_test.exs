defmodule VoiceAssistant.VADTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.{TestAudio, VAD}

  defp detector, do: VAD.new(frame_ms: 20, silence_ms: 100)

  test "silence is not speech" do
    vad = detector()
    {vad, event} = VAD.push(vad, TestAudio.silence(20))

    assert event == :none
    refute VAD.speaking?(vad)
  end

  test "a loud frame starts speech" do
    {vad, event} = VAD.push(detector(), TestAudio.tone(20))

    assert event == :speech_start
    assert VAD.speaking?(vad)
  end

  test "a pause shorter than the window does not end it (TURN-3)" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))

    {vad, event} = VAD.push(vad, TestAudio.silence(20))
    assert event == :none
    assert VAD.speaking?(vad)
  end

  test "silence for the whole window ends it (TURN-3)" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))

    {events, _vad} =
      Enum.map_reduce(1..5, vad, fn _, vad ->
        {vad, event} = VAD.push(vad, TestAudio.silence(20))
        {event, vad}
      end)

    assert Enum.take(events, 4) == [:none, :none, :none, :none]
    assert List.last(events) == :speech_end
  end

  test "the window counts the audio's milliseconds, not the frame size (TURN-3)" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(100))

    # 100 ms frames are what the transport allows and a browser sends (XPORT-2):
    # one quiet frame is the whole 100 ms window, not a fifth of it.
    {_vad, event} = VAD.push(vad, TestAudio.silence(100))
    assert event == :speech_end
  end

  test "a short frame spends only its own milliseconds of the window (TURN-3)" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))

    {vad, event} = VAD.push(vad, TestAudio.silence(10))
    assert event == :none

    {_vad, event} = VAD.push(vad, TestAudio.silence(90))
    assert event == :speech_end
  end

  test "speech resumes without a second start event" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.silence(20))
    {vad, event} = VAD.push(vad, TestAudio.tone(20))

    assert event == :none
    assert VAD.speaking?(vad)
  end
end
