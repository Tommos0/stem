defmodule VoiceAssistant.CallTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, TestAudio}

  setup do
    id = "call-#{System.unique_integer([:positive])}"
    {:ok, _pid} = Call.start(id, self())
    on_exit(fn -> Call.close(id) end)
    %{id: id}
  end

  test "a call starts idle and says so (TURN-1, TURN-2)", %{id: id} do
    assert Call.state(id) == :idle
    assert_receive {:voice, {:state, :idle}}
  end

  test "speech moves the call to listening (TURN-1, TURN-3)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(40))

    assert Call.state(id) == :listening
    assert_receive {:voice, {:state, :listening}}
  end

  test "end of speech starts the utterance and plays it back (PIPE-3, TURN-2)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:state, :thinking}}, 500
    assert_receive {:voice, {:state, :speaking}}, 500
    assert_receive {:voice, {:audio, audio}}, 500
    assert byte_size(audio) > 0
    assert_receive {:voice, {:state, :listening}}, 1000
  end

  test "the time to first audio is measured from the end of speech (PIPE-8, LAT-1)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:timing, ms}}, 2000
    assert is_integer(ms)
    assert ms >= 0
  end

  test "a browser's 100 ms frames end the utterance after the configured window (TURN-3)", %{
    id: id
  } do
    TestAudio.feed(id, TestAudio.tone(100), 100)
    TestAudio.feed(id, TestAudio.silence(900), 100)

    assert_receive {:voice, {:state, :thinking}}, 500

    audio = collect_audio()
    assert byte_size(audio) > 3_000
    # 800 ms of speech and its window, not the four seconds a window counted per
    # frame rather than per millisecond gives.
    assert byte_size(audio) < 32_000
  end

  test "speech while speaking is a barge-in and stops the audio (TURN-4)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 500
    assert_receive {:voice, {:audio, _}}, 500

    TestAudio.feed(id, TestAudio.tone(20))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500
    assert_receive {:voice, {:state, :listening}}, 500
    assert Call.state(id) == :listening
    refute_receive {:voice, {:audio, _}}, 150
  end

  test "speech while thinking is a barge-in too (TURN-5)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :thinking}}, 500
    TestAudio.feed(id, TestAudio.tone(20))

    assert_receive {:voice, {:state, :listening}}, 500
    assert Call.state(id) == :listening
  end

  test "a call's child spec is temporary, so it is not restarted (SESS-1, SESS-2)" do
    assert Call.child_spec(id: "spec-check", socket: self()).restart == :temporary
  end

  test "a stopped call is no longer running (SESS-1)", %{id: id} do
    pid = GenServer.whereis(Call.via(id))
    ref = Process.monitor(pid)

    Call.close(id)

    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 500
    assert Call.state(id) == nil
  end

  # Every audio frame the call hands the socket until it stops sending them.
  defp collect_audio(acc \\ <<>>) do
    receive do
      {:voice, {:audio, frame}} -> collect_audio(acc <> frame)
    after
      300 -> acc
    end
  end
end
