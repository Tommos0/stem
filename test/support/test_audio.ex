defmodule VoiceAssistant.TestAudio do
  @moduledoc false
  # PCM the tests speak with: exact levels, so a voice-activity assertion is
  # about the detector and not about a recorded room.

  @rate 16_000

  def rate, do: @rate

  def silence(ms), do: :binary.copy(<<0::signed-little-16>>, div(@rate * ms, 1000))

  def tone(ms, amplitude \\ 9000) do
    for n <- 0..(div(@rate * ms, 1000) - 1), into: <<>> do
      <<round(amplitude * :math.sin(2 * :math.pi() * 440 * n / @rate))::signed-little-16>>
    end
  end

  # The tone a test barges in with: louder than the audio a reply plays
  # (`tone/2`'s default), because a frame the echo gate can hear over its own
  # playout is the only one that is the user's (TURN-16, TURN-17).
  def barge_in(ms), do: tone(ms, 26_000)

  def frames(pcm, ms \\ 20), do: VoiceAssistant.Audio.frames(pcm, @rate, ms)

  def feed(call, pcm, ms \\ 20) do
    for frame <- frames(pcm, ms), do: VoiceAssistant.Call.audio(call, frame)
    :ok
  end
end
