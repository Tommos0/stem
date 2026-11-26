defmodule VoiceAssistant.CallTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeSTT, TestAudio}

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

    TestAudio.feed(id, TestAudio.tone(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500
    assert_receive {:voice, {:state, :listening}}, 500
    assert Call.state(id) == :listening
    refute_receive {:voice, {:audio, _}}, 150
  end

  test "speech while thinking is a barge-in too (TURN-5)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :thinking}}, 500
    TestAudio.feed(id, TestAudio.tone(60))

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

  test "a hypothesis from the stage reaches the socket while you are still speaking (PROV-3)" do
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(300))

    assert_receive {:voice, {:partial, %{transcript: text}}}, 500
    assert text =~ "heard"
    assert Call.state(id) == :listening
  end

  test "the stage's final is sent when the speech ends (PROV-3)" do
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:final, %{transcript: text}}}, 1000
    assert text =~ "heard"
  end

  test "a barge-in leaves the interrupted utterance with no final (PIPE-6)" do
    parent = self()

    # A provider that never answers, so the only thing a final could come from
    # is the stage the barge-in closed.
    reply = fn _, _ ->
      send(parent, {:transcribing, self()})
      receive do: (:never -> {:ok, "too late"})
    end

    {id, _pid} = start_stt_call(reply: reply)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 1000

    TestAudio.feed(id, TestAudio.tone(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500
    refute_receive {:voice, {:final, _}}, 300
  end

  test "a call whose stage has no key says so and carries on (PROV-7, PIPE-7)" do
    id = "call-nokey-#{System.unique_integer([:positive])}"

    {:ok, _pid} =
      Call.start(id, self(), stt: [provider: VoiceAssistant.Speech.STT.Groq, api_key: nil])

    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(60))

    assert_receive {:voice, {:error, {:stt, message}}}, 500
    assert message =~ ":stt"
    assert message =~ "no key"

    # The call is still a call: it hears the rest of the utterance and answers.
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 1000
    assert_receive {:voice, {:audio, audio}}, 500
    assert byte_size(audio) > 0
  end

  # TURN-10: a click that never holds above the threshold is not an utterance,
  # so no stage is opened and no vendor is asked anything.
  test "a click that never confirms opens no stage (TURN-10)" do
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(20))
    TestAudio.feed(id, TestAudio.silence(200))

    refute_receive {:voice, {:state, :thinking}}, 200
    refute_receive {:voice, {:log, %{text: "open" <> _}}}, 100
    refute_receive {:voice, {:final, _}}, 100
    assert Call.state(id) == :idle
  end

  # TURN-10: the utterance starts with the frames the confirmation kept, not
  # with the frame that confirmed it.
  test "the pre-roll is the utterance's first audio (TURN-10)" do
    id = "call-preroll-#{System.unique_integer([:positive])}"

    {:ok, _pid} = Call.start(id, self(), stt: VoiceAssistant.FakeSTT.defaults(), pre_roll_ms: 100)
    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(20))
    TestAudio.feed(id, TestAudio.silence(40))
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # 60 ms of speech and the 100 ms silence window would be this much; the tone
    # and the quiet that came before the confirmation are on top of it.
    audio = collect_audio()
    assert byte_size(audio) > (60 + 100) * 32
  end

  # TURN-11: speech that never grows past the minimum is dropped — no final, no
  # transcript, and the call does not move.
  test "an utterance too short to transcribe leaves no transcript (TURN-11)" do
    id = "call-short-#{System.unique_integer([:positive])}"

    {:ok, _pid} =
      Call.start(id, self(), stt: VoiceAssistant.FakeSTT.defaults(), min_utterance_ms: 200)

    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{text: "discarded, 60 ms of speech"}}}, 500
    refute_receive {:voice, {:final, _}}, 200
    refute_receive {:voice, {:state, :thinking}}, 100
    assert Call.state(id) == :listening
  end

  # LOG-1, LOG-2: a line per event, in the order the events happen, each with
  # the time since the call started.
  test "the call emits a line per event, in order and with a monotonic time (LOG-1, LOG-2)" do
    # `setup`'s own call shares this socket, and its idle line is already in the
    # mailbox: a line is stamped from the call it belongs to, so two calls'
    # lines in one list are not one increasing sequence. They go before this
    # test's own call starts, and what is left is one call's lines.
    flush_voice()
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    lines = log_lines()

    for %{at: at, kind: kind, text: text} <- lines do
      assert is_integer(at) and at >= 0
      assert is_binary(kind) and kind != ""
      assert is_binary(text)
      refute String.contains?(text, "\n")
    end

    times = Enum.map(lines, & &1.at)
    assert times == Enum.sort(times)

    texts = Enum.map(lines, & &1.text)
    assert index_of(texts, "start, level") < index_of(texts, "open VoiceAssistant.FakeSTT")
    assert index_of(texts, "open VoiceAssistant.FakeSTT") < index_of(texts, "end, level")
    assert index_of(texts, "end, level") < index_of(texts, "close")
    assert Enum.any?(texts, &(&1 =~ ~r/^(partial|final) request, \d+ ms of audio$/))
    assert "thinking" in texts
  end

  # LOG-3: the line that decides an utterance says what it heard.
  test "the onset line records the level that decided it (LOG-3)" do
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(60))

    assert_receive {:voice, {:log, %{kind: "speech", text: text}}}, 500
    assert text =~ ~r/^start, level 0\.\d{3}$/
  end

  # LOG-4: the line is a message to the socket, and the audio path does not wait
  # for it — the frames keep arriving and the utterance still ends.
  test "a line reaches the socket while the audio keeps flowing (LOG-4)" do
    {id, _pid} = start_stt_call()

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{at: at}}}, 500
    assert is_integer(at)
    assert_receive {:voice, {:audio, frame}}, 1000
    assert byte_size(frame) > 0
    assert_receive {:voice, {:log, %{kind: "timing", text: text}}}, 2000
    assert text =~ "to first audio"
  end

  # Every log line of one round trip, in the order the socket received them, up
  # to the timing line that ends the utterance (LOG-1).
  # Everything the calls started so far have already sent, so that what is read
  # next belongs to the call the test is about. A message is in the mailbox
  # before the send that put it there returns, and `Call.start/3` returns after
  # the call's `init/1` has sent its first events, so there is nothing to wait
  # for here.
  defp flush_voice do
    receive do
      {:voice, _} -> flush_voice()
    after
      0 -> :ok
    end
  end

  defp log_lines(acc \\ []) do
    receive do
      {:voice, {:log, %{kind: "timing"} = line}} ->
        Enum.reverse([line | acc])

      {:voice, {:log, line}} ->
        log_lines([line | acc])

      {:voice, _other} ->
        log_lines(acc)
    after
      3_000 ->
        flunk("no timing line arrived; the lines so far were #{inspect(Enum.reverse(acc))}")
    end
  end

  defp index_of(texts, prefix) do
    case Enum.find_index(texts, &String.starts_with?(&1, prefix)) do
      nil -> flunk("no line starting #{inspect(prefix)} among #{inspect(texts)}")
      index -> index
    end
  end

  # PROV-9, PIPE-6: a stage that failed is stopped, not merely forgotten. Left
  # running it went on asking its vendor about the utterance — the whole audio
  # again, every interval, with the call no longer listening to its events — so
  # one failure, a rate limit say, became one request after another for the
  # rest of the call.
  test "a stage that failed stops asking its vendor (PROV-9, PIPE-6)" do
    id = "call-stage-error-#{System.unique_integer([:positive])}"
    test = self()
    counter = :counters.new(1, [])

    reply = fn _, _ ->
      :counters.add(counter, 1, 1)
      send(test, {:asked, :counters.get(counter, 1)})
      {:error, {:status, 429}}
    end

    settings =
      FakeSTT.defaults()
      |> Keyword.merge(partial_interval_ms: 30, min_audio_ms: 20, timeout_ms: 500, reply: reply)

    {:ok, _pid} = Call.start(id, self(), stt: settings)
    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(200))

    assert_receive {:asked, _}, 500
    assert_receive {:voice, {:error, {:stt, {:status, 429}}}}, 500

    # A request already in flight may still answer; the one after it may not.
    drain_asked(200)
    refute_receive {:asked, _}, 300

    # And the call is still a call (PIPE-7).
    assert Call.state(id) == :listening
  end

  # A call whose speech-to-text stage is the tests' fake rather than the
  # environment's (PROV-3): what it answers is in the settings.
  defp start_stt_call(settings \\ []) do
    id = "call-stt-#{System.unique_integer([:positive])}"

    stt = Keyword.merge(VoiceAssistant.FakeSTT.defaults(), settings)

    {:ok, pid} = Call.start(id, self(), stt: stt)
    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  # Swallows the answers of the requests already in flight when the stage was
  # stopped, so that what is asserted after them is about the requests that
  # would follow.
  defp drain_asked(quiet_ms) do
    receive do
      {:asked, _} -> drain_asked(quiet_ms)
    after
      quiet_ms -> :ok
    end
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
