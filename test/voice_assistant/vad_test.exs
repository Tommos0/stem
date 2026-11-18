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

  test "speech resumes without a second start event" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.silence(20))
    {vad, event} = VAD.push(vad, TestAudio.tone(20))

    assert event == :none
    assert VAD.speaking?(vad)
  end
end
