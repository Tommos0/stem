defmodule VoiceAssistant.VADTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.{TestAudio, VAD}
  alias VoiceAssistant.VAD.Energy

  # SHERPA-16: the detector a call runs when none is named is the service's, so a
  # test of the level-based one names it — as the suite's configuration does,
  # having no service to score with.
  defp detector,
    do: VAD.new(provider: Energy, frame_ms: 20, silence_ms: 100, onset_confirm_ms: 20)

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

  # TURN-10: onset is a run of audio above the threshold, not one frame.
  test "a run shorter than the confirmation window is not speech (TURN-10)" do
    vad = VAD.new(provider: Energy, frame_ms: 20, silence_ms: 100, onset_confirm_ms: 60)

    {vad, event} = VAD.push(vad, TestAudio.tone(40))
    assert event == :none
    refute VAD.speaking?(vad)

    # A dip under the threshold breaks the run.
    {vad, :none} = VAD.push(vad, TestAudio.silence(20))
    {vad, :none} = VAD.push(vad, TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.tone(20))
    {vad, event} = VAD.push(vad, TestAudio.tone(20))

    assert event == :speech_start
    assert VAD.speaking?(vad)
  end

  test "the confirmation run is the utterance's first speech (TURN-10)" do
    vad = VAD.new(provider: Energy, frame_ms: 20, silence_ms: 100, onset_confirm_ms: 60)
    {vad, :none} = VAD.push(vad, TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.tone(20))
    {vad, :speech_start} = VAD.push(vad, TestAudio.tone(20))

    assert VAD.spoken_ms(vad) == 60
  end

  # TURN-11: what the utterance holds above the threshold, and nothing else.
  test "speech below the threshold does not count towards the minimum (TURN-11)" do
    vad = detector()

    {vad, :speech_start} = VAD.push(vad, TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.silence(20))
    # Between the two thresholds: it holds the utterance open, and it is not
    # speech.
    {vad, :none} = VAD.push(vad, TestAudio.tone(20, 1_200))

    assert VAD.spoken_ms(vad) == 40
  end

  test "speech resumes without a second start event" do
    {vad, :speech_start} = VAD.push(detector(), TestAudio.tone(20))
    {vad, :none} = VAD.push(vad, TestAudio.silence(20))
    {vad, event} = VAD.push(vad, TestAudio.tone(20))

    assert event == :none
    assert VAD.speaking?(vad)
  end
end
