defmodule VoiceAssistant.Speech.TTSTest do
  # The synthesis stage the pipeline drives (PROV-2, PROV-5): clauses in, audio
  # out, in the order they were given, as the vendor writes it, and cancellable
  # at any moment.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Audio
  alias VoiceAssistant.FakeTTS
  alias VoiceAssistant.Speech.TTS
  alias VoiceAssistant.TestAudio

  setup do
    %{tag: make_ref()}
  end

  test "a stage is opened, given a clause and read as its audio arrives (PROV-2, PROV-5)",
       %{tag: tag} do
    stream = open(tag, settings())

    TTS.say(stream, "a clause of the reply")

    # The framing is the transport's own (XPORT-2): 20 ms of PCM16 at 16 kHz.
    assert_receive {^tag, {:audio, frame}}, 500
    assert byte_size(frame) == Audio.frame_bytes(16_000, 20)

    # And the clause is spoken once its audio is complete.
    assert_receive {^tag, {:spoken, "a clause of the reply"}}, 500
  end

  # VOICE-2: a stage pointed at another voice between two clauses finishes the
  # clause already given with the provider and settings it was asked of, and asks
  # the next one of the new voice — nothing of the first is asked for again, and
  # the framing stays the transport's own (XPORT-2).
  test "a stage switched between clauses asks the next one of the new voice (VOICE-2)",
       %{tag: tag} do
    stream = open(tag, settings(audio: TestAudio.tone(60)))

    TTS.say(stream, "the clause before the switch")
    assert_receive {^tag, {:spoken, "the clause before the switch"}}, 500

    # The clause in flight is the one before the switch, and its audio is the
    # provider's it was asked of.
    assert frames_within(tag, 200) == Audio.frames(TestAudio.tone(60), 16_000, 20)

    # The call's voice changes here, between two clauses.
    TTS.set_voice(stream, FakeTTS, settings(audio: TestAudio.tone(120)))

    TTS.say(stream, "the clause after the switch")

    # What the stage asks next is the new voice's: the audio its settings name,
    # in frames of the transport's own length.
    frames = frames_within(tag, 500)

    assert frames == Audio.frames(TestAudio.tone(120), 16_000, 20)
    assert_receive {^tag, {:spoken, "the clause after the switch"}}, 500

    # And the clause before it was spoken once, not asked for again.
    refute_received {^tag, {:spoken, "the clause before the switch"}}
  end

  test "audio handed over in parts is framed as the parts arrive (PROV-12)", %{tag: tag} do
    parent = self()

    # A vendor that writes a clause as it goes: the first half is handed over,
    # and the second only once the test lets it.
    reply = fn _text, _settings, sink ->
      sink.(TestAudio.tone(100))
      send(parent, {:handed_over, :first, self()})

      receive do
        :the_rest -> :ok
      end

      sink.(TestAudio.tone(100))
      {:ok, :spoken}
    end

    stream = open(tag, settings(reply: reply))
    TTS.say(stream, "a clause in parts")

    # The first half's frames are out while the vendor still has the clause in
    # hand, as frames of the transport's own length (XPORT-2): the stage speaks
    # what has arrived instead of waiting for the whole of it (PROV-12).
    assert_receive {:handed_over, :first, task}, 500

    # The frames of the first half, as the transport cuts them (XPORT-2).
    assert frames_within(tag, 200) == Audio.frames(TestAudio.tone(100), 16_000, 20)

    refute_receive {^tag, {:spoken, _text}}, 50

    send(task, :the_rest)

    # And the second half once the vendor writes it, the clause ending after the
    # last frame of it.
    assert events(tag, 1) ==
             Enum.map(Audio.frames(TestAudio.tone(100), 16_000, 20), &{:audio, &1}) ++
               [{:spoken, "a clause in parts"}]
  end

  test "two clauses are spoken in the order they were given (PROV-2, PROV-5)", %{tag: tag} do
    # Each clause answers with its own length of audio, so whose frames are
    # whose is visible in the order they arrive.
    reply = fn text, settings, sink ->
      audio = if text == "the first clause", do: TestAudio.tone(60), else: TestAudio.tone(20)
      FakeTTS.speak(audio, settings, sink)
    end

    stream = open(tag, settings(reply: reply))

    TTS.say(stream, "the first clause")
    TTS.say(stream, "the second one")

    # One request at a time: the second clause's audio only starts once the
    # first one is spoken, however fast the second one could be answered.
    assert events(tag, 2) ==
             Enum.map(Audio.frames(TestAudio.tone(60), 16_000, 20), &{:audio, &1}) ++
               [{:spoken, "the first clause"}] ++
               Enum.map(Audio.frames(TestAudio.tone(20), 16_000, 20), &{:audio, &1}) ++
               [{:spoken, "the second one"}]
  end

  test "closing ends the stream once what was given is spoken (PROV-2)", %{tag: tag} do
    stream = open(tag, settings())
    ref = Process.monitor(stream)

    TTS.say(stream, "the last clause")
    TTS.close(stream)

    assert {:spoken, "the last clause"} = List.last(events(tag, 1))
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, _}, 100
  end

  test "closing a stage with nothing left to say emits nothing (PROV-2)", %{tag: tag} do
    stream = open(tag, settings())
    ref = Process.monitor(stream)

    TTS.close(stream)

    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, _}, 100
  end

  test "a stopped stage abandons the clause in flight (PROV-2, PROV-5)", %{tag: tag} do
    parent = self()

    reply = fn _text, _settings, _sink ->
      send(parent, {:synthesizing, self()})
      receive do: (:never -> {:ok, :spoken})
    end

    stream = open(tag, settings(reply: reply))
    ref = Process.monitor(stream)

    TTS.say(stream, "a clause nobody hears")
    assert_receive {:synthesizing, task}, 500

    task_ref = Process.monitor(task)
    TTS.stop(stream)

    assert_receive {:DOWN, ^task_ref, :process, ^task, :killed}, 500
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, _}, 100
  end

  test "a clause the provider cannot speak is an event, and the stage carries on (PROV-9)",
       %{tag: tag} do
    reply = fn text, settings, sink ->
      if text == "the one that fails",
        do: {:error, :boom},
        else: FakeTTS.speak(TestAudio.tone(20), settings, sink)
    end

    stream = open(tag, settings(reply: reply))

    TTS.say(stream, "the one that fails")
    TTS.say(stream, "the one after it")

    assert_receive {^tag, {:error, {:tts, :boom}}}, 500
    assert_receive {^tag, {:spoken, "the one after it"}}, 500
  end

  test "a provider that never answers times out, and the stage carries on (PROV-9)", %{tag: tag} do
    reply = fn
      "the one after it", settings, sink ->
        FakeTTS.speak(TestAudio.tone(20), settings, sink)

      _text, _settings, _sink ->
        receive do: (:never -> {:ok, :spoken})
    end

    stream = open(tag, settings(reply: reply, timeout_ms: 50))

    TTS.say(stream, "a clause")
    TTS.say(stream, "the one after it")

    assert_receive {^tag, {:error, {:tts, :timeout}}}, 500
    assert_receive {^tag, {:spoken, "the one after it"}}, 500
  end

  defp settings(extra \\ []), do: Keyword.merge(FakeTTS.defaults(), extra)

  # A stage the test opened itself, supervised by it: shortened to the call the
  # pipeline makes, so it is the real `open/3` path under test.
  defp open(tag, settings) do
    start_supervised!(%{
      id: {FakeTTS, tag},
      start: {__MODULE__, :start_stage, [self(), tag, settings]}
    })
  end

  @doc false
  def start_stage(owner, tag, settings), do: TTS.open(FakeTTS, owner, tag, settings)

  # Every event the stage sent, in the order it sent them, up to and including
  # the `count`th clause spoken.
  defp events(tag, count), do: collect(tag, count, [])

  defp collect(_tag, 0, events), do: Enum.reverse(events)

  defp collect(tag, left, events) do
    receive do
      {^tag, {:spoken, _text} = spoken} -> collect(tag, left - 1, [spoken | events])
      {^tag, event} -> collect(tag, left, [event | events])
    after
      1_000 -> Enum.reverse(events)
    end
  end

  # The frames that have arrived by now, collected within a window rather than
  # until a clause ends: what a stage emitted while the vendor still had the
  # clause in hand.
  defp frames_within(tag, ms, frames \\ []) do
    receive do
      {^tag, {:audio, frame}} -> frames_within(tag, ms, [frame | frames])
    after
      ms -> Enum.reverse(frames)
    end
  end
end
