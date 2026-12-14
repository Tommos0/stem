defmodule VoiceAssistant.CallTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.{
    Call,
    FakeLLM,
    FakeSTT,
    FakeTTS,
    Fixtures,
    Providers,
    Recording,
    Session,
    TestAudio,
    TestTool
  }

  alias VoiceAssistant.Speech.STT.Sherpa
  alias VoiceAssistant.Speech.TTS.Piper

  # The local recogniser the tree offers as a speech-to-text vendor, and its
  # model (LAB-7, SHERPA-7).
  @parakeet "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"

  setup do
    id = "call-#{System.unique_integer([:positive])}"
    {:ok, _pid} = call(id)
    on_exit(fn -> Call.close(id) end)
    %{id: id}
  end

  test "a call starts idle and says so (TURN-1, TURN-2)", %{id: id} do
    assert Call.state(id) == :idle
    assert_receive {:voice, {:state, :idle}}
  end

  # PROV-14: a stage the call is handed another provider for is that provider's
  # own stage — its own address and none of the configured vendor's key — which
  # is what a lab page's choice of the local voice does (`specs/lab.md`, LAB-7).
  # The tree's own configuration is the local service's voice (PROV-15), so
  # piper is another provider than the configured one; no stage is opened here,
  # since what is asserted is the settings the call started its stage with.
  test "a stage handed another provider starts from that provider's defaults (PROV-14)" do
    refute Providers.settings(:tts)[:provider] == Piper

    id = "call-#{System.unique_integer([:positive])}"

    {:ok, pid} =
      Call.start(id, self(),
        stages: [],
        tts: [provider: Piper, model: "en_US-lessac-medium", voice: "en_US-lessac-medium"]
      )

    on_exit(fn -> Call.close(id) end)

    settings = :sys.get_state(pid).tts_settings

    assert settings[:provider] == Piper
    assert settings[:url] == Piper.defaults()[:url]
    assert settings[:url] != Providers.settings(:tts)[:url]
    assert settings[:api_key] == nil
    assert settings[:model] == "en_US-lessac-medium"
    assert settings[:voice] == "en_US-lessac-medium"
  end

  # VOICE-1, VOICE-9: a running call is pointed at another voice — piper, with a
  # service standing in for it (HARNESS-6) — without ending it, and the line it
  # writes names the provider, the model and the voice its stage now runs with
  # (LOG-8, LOG-9).
  test "a running call is pointed at another voice (VOICE-1, VOICE-9)" do
    {id, pid} = start_call(tts: [plug: piper_service()])

    assert {:ok, text} = Call.choose_voice(id, piper_choice())
    assert text == "Now speaking with Piper: en_US-lessac-medium."

    assert_receive {:voice,
                    {:log, %{source: "tts", kind: "voice", text: line, figures: figures}}},
                   1_000

    assert line == "speaking with Piper: en_US-lessac-medium"

    assert %{
             "provider" => provider,
             "model" => "en_US-lessac-medium",
             "voice" => "en_US-lessac-medium"
           } = figures

    assert provider == inspect(Piper)

    # The same call, speaking with the voice it was pointed at ...
    assert %{
             provider: Piper,
             model: "en_US-lessac-medium",
             voice: "en_US-lessac-medium"
           } = :sys.get_state(pid).tts_settings |> Map.new()

    # ... and a call still: what is said to it next is spoken back, in the new
    # voice.
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:audio, _frame}}, 2_000

    assert_receive {:voice,
                    {:log, %{kind: "tts", text: "spoken " <> _, figures: %{"provider" => spoke}}}},
                   2_000

    assert spoke == inspect(Piper)
  end

  # VOICE-2: a reply in flight is switched between two clauses. The clause being
  # spoken when the switch lands finishes with the provider it was asked of, and
  # the clause after it is asked of the new one — and the first is not asked for
  # again.
  test "a reply in flight is switched between two clauses (VOICE-2)" do
    {id, _pid} =
      start_call(
        tools: [granted: ["test:tool"], tools: [TestTool], notify: self(), hold: true],
        llm: [
          deltas: ["Hello there. "],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["How are you?"]
        ],
        tts: [audio: TestAudio.tone(200), plug: piper_service()]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # The clause the reply began with was spoken by the provider the call
    # started with.
    assert_receive {:voice,
                    {:log, %{kind: "tts", text: "spoken \"Hello there.\"" <> _, figures: first}}},
                   2_000

    assert first["provider"] == inspect(FakeTTS)

    # The turn is held by its tool call, so this is the moment between the two
    # clauses: the switch lands here.
    assert_receive {:tool_run, %{pid: tool}}, 2_000
    assert {:ok, _text} = Call.choose_voice(id, piper_choice())
    send(tool, :go)

    # The clause after the switch is the new voice's ...
    assert_receive {:voice,
                    {:log, %{kind: "tts", text: "spoken \"How are you?\"" <> _, figures: second}}},
                   2_000

    assert second["provider"] == inspect(Piper)

    # ... and the clause before it was not asked for a second time.
    refute_received {:voice, {:log, %{kind: "tts", text: "spoken \"Hello there.\"" <> _}}}
  end

  # VOICE-3, VOICE-10: a voice configuration does not offer is refused with the
  # message saying which one it offers, and the call goes on speaking with the
  # voice it had.
  test "a voice configuration does not offer is refused (VOICE-3, VOICE-10)" do
    {id, pid} = start_call([])

    assert {:error, message} = Call.choose_voice(id, %{"vendor" => "Piper", "model" => "nope"})
    assert message =~ ~s("nope" is not a Piper tts model)
    assert message =~ "en_US-lessac-medium"

    assert_receive {:voice, {:log, %{source: "tts", kind: "error", text: line}}}, 1_000
    assert line == "voice not changed: " <> message

    assert :sys.get_state(pid).tts_settings[:provider] == FakeTTS
    assert_speaks_with(id, FakeTTS)
  end

  # VOICE-4: a provider that cannot be opened — here a service that answers that
  # it is not there — is refused with its own message, and the call keeps the
  # voice it had (PIPER-6).
  test "a provider that cannot be opened is refused (VOICE-4)" do
    {id, pid} = start_call(tts: [plug: piper_service(503)])

    assert {:error, message} = Call.choose_voice(id, piper_choice())
    assert message =~ "cannot reach piper"
    assert message =~ "it answered 503"

    assert_receive {:voice, {:log, %{source: "tts", kind: "error", text: line}}}, 1_000
    assert line =~ "voice not changed"

    assert :sys.get_state(pid).tts_settings[:provider] == FakeTTS
    assert_speaks_with(id, FakeTTS)
  end

  # VOICE-5: the switch is the call's and not the configuration's, so a call
  # started after it speaks with the stage configuration gives (PROV-6).
  test "a switch changes no configuration (VOICE-5)" do
    configured = Providers.settings(:tts)
    {id, _pid} = start_call(tts: [plug: piper_service()])

    assert {:ok, _text} = Call.choose_voice(id, piper_choice())
    assert Providers.settings(:tts) == configured

    plain = "call-#{System.unique_integer([:positive])}"
    {:ok, plain_pid} = Call.start(plain, self(), stages: [])
    on_exit(fn -> Call.close(plain) end)

    assert %{provider: provider} = :sys.get_state(plain_pid).tts_settings |> Map.new()
    assert provider == configured[:provider]
    refute provider == Piper
  end

  # VOICE-12: the provider is checked off the call's own process, so the call
  # answers while it is being checked — the audio path never waits for a switch
  # (LAT-1, LOG-4).
  test "the call answers while the new provider is being checked (VOICE-12)" do
    {id, _pid} = start_call(tts: [plug: slow_service()])

    task = Task.async(fn -> Call.choose_voice(id, piper_choice()) end)

    # The service has the request and has not answered it: the switch is being
    # checked right now.
    assert_receive {:checking, service}, 1_000

    # And the call is not held by it: it answers what it is asked, at once.
    assert Call.state(id) == :idle

    send(service, :go)
    assert {:ok, _text} = Task.await(task, 5_000)
  end

  # HEAR-1, HEAR-11: a running call is pointed at another recogniser — the local
  # one, with a service standing in for it (HARNESS-6, PROV-17) — without ending
  # it, and the line it writes names the provider and model its stage now hears
  # with (LOG-8, LOG-9).
  test "a running call is pointed at another recogniser (HEAR-1, HEAR-11)" do
    {id, pid} =
      start_call(stt: [plug: parakeet_service(), timeout_ms: 3_000, partial_interval_ms: 100])

    assert {:ok, text} = Call.choose_hearing(id, parakeet_choice())
    assert text == "Now hearing with Parakeet: #{@parakeet}."

    assert_receive {:voice, {:log, %{source: "stt", kind: "stt", text: line, figures: figures}}},
                   1_000

    assert line == "hearing with Parakeet: #{@parakeet}"
    assert %{"provider" => provider, "model" => @parakeet} = figures
    assert provider == inspect(Sherpa)

    # The same call, hearing with the recogniser it was pointed at ...
    assert %{provider: Sherpa, model: @parakeet} = :sys.get_state(pid).stt_settings |> Map.new()

    # ... and held to that recogniser's share of the utterance, since what a final
    # costs is the new provider's own answer (LAT-9, SHERPA-7).
    assert :sys.get_state(pid).voice[:stt_budget_ms] == 1200

    # ... and a call still: what is said to it next is transcribed, and answered.
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:audio, _frame}}, 2_000
  end

  # HEAR-2, HEAR-4: the utterance being transcribed when the switch lands finishes
  # with the provider it was opened with, and the utterance after it is the new
  # one's — whose hypotheses are what the page is shown.
  test "the next utterance is the recogniser the switch named (HEAR-2, HEAR-4)" do
    {id, _pid} =
      start_call(stt: [plug: parakeet_service(), timeout_ms: 3_000, partial_interval_ms: 100])

    # The stage the call started with is transcribing this utterance.
    TestAudio.feed(id, TestAudio.tone(300))
    assert_receive {:voice, {:partial, %{transcript: text}}}, 500
    assert text =~ "heard"

    assert {:ok, _text} = Call.choose_hearing(id, parakeet_choice())

    # The utterance ends, and its final is the provider it was opened with ...
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:final, %{transcript: final}}}, 1_000
    assert final =~ "heard"

    # ... and once the reply is over — the call is listening again, and not
    # speaking over what is said to it (TURN-18) — the one after it is
    # transcribed by the recognition the service answers, which is the
    # hypothesis the page is shown (XPORT-4, VIEW-2).
    assert wait_until(fn -> Call.state(id) == :listening end)
    TestAudio.feed(id, TestAudio.barge_in(300))
    assert_receive {:voice, {:partial, %{transcript: "hallo"}}}, 5_000
  end

  # HEAR-5: a recogniser configuration does not offer is refused with the message
  # saying which ones it offers, and the call goes on hearing with the one it had.
  test "a recogniser configuration does not offer is refused (HEAR-5)" do
    {id, pid} = start_call([])

    assert {:error, message} =
             Call.choose_hearing(id, %{"vendor" => "Parakeet", "model" => "nope"})

    assert message =~ ~s("nope" is not a Parakeet stt model)
    assert message =~ @parakeet

    assert_receive {:voice, {:log, %{source: "stt", kind: "error", text: line}}}, 1_000
    assert line == "hearing not changed: " <> message

    assert :sys.get_state(pid).stt_settings[:provider] == FakeSTT
  end

  # HEAR-6: a provider that could not transcribe now — here a service that does
  # not have the model — is refused with its own message, and the call keeps the
  # recogniser it had (PROV-17).
  test "a provider that could not transcribe now is refused (HEAR-6)" do
    {id, pid} =
      start_call(
        stt: [
          plug: parakeet_service(["some-other-model"]),
          timeout_ms: 3_000,
          partial_interval_ms: 100
        ]
      )

    assert {:error, message} = Call.choose_hearing(id, parakeet_choice())
    assert message =~ "has no recogniser"
    assert message =~ "some-other-model"

    assert_receive {:voice, {:log, %{source: "stt", kind: "error", text: line}}}, 1_000
    assert line =~ "hearing not changed"

    assert :sys.get_state(pid).stt_settings[:provider] == FakeSTT

    # And the call still hears: the stage it had transcribes the next utterance.
    TestAudio.feed(id, TestAudio.tone(300))
    assert_receive {:voice, {:partial, %{transcript: text}}}, 500
    assert text =~ "heard"
  end

  # HEAR-7: the switch is the call's and not the configuration's, so a call
  # started after it hears with the stage configuration gives (PROV-6).
  test "a switch changes no configuration (HEAR-7)" do
    configured = Providers.settings(:stt)

    {id, _pid} =
      start_call(stt: [plug: parakeet_service(), timeout_ms: 3_000, partial_interval_ms: 100])

    assert {:ok, _text} = Call.choose_hearing(id, parakeet_choice())
    assert Providers.settings(:stt) == configured

    plain = "call-#{System.unique_integer([:positive])}"
    {:ok, plain_pid} = Call.start(plain, self(), stages: [])
    on_exit(fn -> Call.close(plain) end)

    assert %{provider: provider} = :sys.get_state(plain_pid).stt_settings |> Map.new()
    assert provider == configured[:provider]
    refute provider == FakeSTT
  end

  # HEAR-12: a refusal is not the end of anything — the call is still a call, and
  # what is said to it next is transcribed and answered.
  test "a refused switch leaves the call hearing (HEAR-12)" do
    {id, pid} = start_call([])

    assert {:error, _message} = Call.choose_hearing(id, %{"vendor" => "Nope", "model" => "m"})
    assert Process.alive?(pid)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:final, %{transcript: text}}}, 1_000
    assert text =~ "heard"
    assert_receive {:voice, {:audio, _frame}}, 2_000
  end

  # HEAR-14: the recogniser is checked off the call's own process, so the call
  # answers while it is being checked — the audio path never waits for a switch
  # (LAT-1, LOG-4).
  test "the call answers while the new recogniser is being checked (HEAR-14)" do
    {id, _pid} = start_call(stt: [plug: slow_hearing_service(), timeout_ms: 3_000])

    task = Task.async(fn -> Call.choose_hearing(id, parakeet_choice()) end)

    # The service has the request and has not answered it: the switch is being
    # checked right now.
    assert_receive {:checking, service}, 1_000

    # And the call is not held by it: it answers what it is asked, at once, and
    # goes on transcribing with the stage it has.
    assert Call.state(id) == :idle

    TestAudio.feed(id, TestAudio.tone(300))
    assert_receive {:voice, {:partial, %{transcript: text}}}, 3_000
    assert text =~ "heard"

    send(service, :go)
    assert {:ok, _text} = Task.await(task, 5_000)
  end

  # HEAR-3: a switch that lands while an utterance is being transcribed does not
  # rename what was heard before it — the lines of that utterance name the
  # provider it was opened with, and the switch's own line names the new one
  # (LOG-9).
  test "a switch mid-utterance leaves that utterance's lines as they were (HEAR-3)" do
    session = Session.begin()

    {id, _pid} =
      start_call(
        session: session,
        stt: [plug: parakeet_service(), timeout_ms: 3_000, partial_interval_ms: 100]
      )

    TestAudio.feed(id, TestAudio.tone(300))
    assert_receive {:voice, {:partial, %{transcript: text}}}, 500
    assert text =~ "heard"

    assert {:ok, _text} = Call.choose_hearing(id, parakeet_choice())

    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:final, _text}}, 1_000

    lines = await_record(session, id, &Enum.any?(&1, fn line -> line["kind"] == "timing" end))

    heard = Enum.filter(lines, & &1["figures"]["hypothesis"])

    assert Enum.any?(heard, fn line ->
             line["figures"]["hypothesis"] == "final" and
               line["figures"]["provider"] ==
                 inspect(FakeSTT)
           end)

    # The switch's own line is the one that names the new recogniser.
    switch = Enum.find(lines, &(&1["text"] == "hearing with Parakeet: #{@parakeet}"))
    assert switch["figures"]["provider"] == inspect(Sherpa)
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

    # What the stage was asked about is the utterance: the 100 ms of speech and
    # the silence window after it, not the four seconds a window counted per
    # frame rather than per millisecond would give.
    ms = final_audio_ms()
    assert ms >= 100
    assert ms < 1_000
  end

  test "speech while speaking is a barge-in and stops the audio (TURN-4)", %{id: id} do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 500
    assert_receive {:voice, {:audio, _}}, 500

    # Over the reply's own audio, which is the level a barge-in has to clear
    # while the call is playing (TURN-16, TURN-17).
    TestAudio.feed(id, TestAudio.barge_in(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500
    assert_receive {:voice, {:state, :listening}}, 500
    assert Call.state(id) == :listening

    # The frames the clause had already written are drained first (they are the
    # barge-in's — the call drops a frame whose utterance is gone, so nothing
    # after it is a live stream's), and what is refuted is audio that a stream
    # still running would have gone on producing (TURN-4, LAT-2).
    flush_voice()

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

  # PIPE-2: an utterance is a supervised child of the call and the reply's
  # stages are children of it, so cancelling one is a shutdown of a subtree and
  # not a flag a stage has to poll. What the barge-in takes is every process the
  # turn is made of: the utterance the call started (PIPE-1), and the model's
  # and synthesis's streams under it — which is why what they were reading stops
  # with them (PIPE-6).
  test "a barge-in shuts the utterance's subtree down (PIPE-2)" do
    {id, pid} =
      start_call(
        # The model never ends, so nothing but the shutdown can take its stream.
        llm: [deltas: ["One. Two."], never: true],
        tts: [audio: TestAudio.tone(400), parts: 4]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _}}, 500

    utterance = :sys.get_state(pid).utterance_pid
    assert is_pid(utterance)

    %{llm: llm, tts: tts} = :sys.get_state(utterance)
    assert is_pid(llm)
    assert is_pid(tts)

    refs =
      Map.new(%{utterance: utterance, llm: llm, tts: tts}, fn {name, child} ->
        {name, {child, Process.monitor(child)}}
      end)

    # Over the reply's own audio, which is the level a barge-in has to clear
    # (TURN-16, TURN-17).
    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500

    for {name, {child, ref}} <- refs do
      assert_receive {:DOWN, ^ref, :process, ^child, _reason},
                     500,
                     "the #{name} outlived the barge-in"
    end
  end

  # TURN-8, TURN-14, TURN-16, TURN-18: a page whose speakers put the reply back
  # into the microphone plays the call its own audio. It is counted as the
  # assistant's own — no onset, no second utterance and no barge-in on the reply
  # that produced it — and the reply's end says what the gate made of it.
  test "the call's own playout comes back in as the assistant's own audio (TURN-8, TURN-14, TURN-16, TURN-18)" do
    {id, _pid} = start_call(llm: [deltas: ["One."]], tts: [audio: TestAudio.tone(400)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 2_000

    # The frames the call has written, played straight back into it: what a
    # speaker in the same room does, a frame or two late.
    TestAudio.feed(id, played(6), 20)

    refute_receive {:voice, {:interrupted, _}}, 300

    # The gate's own line, once the reply is over: the frames it counted as the
    # assistant's own audio and the level it expected them to be at the most.
    assert_receive {:voice, {:log, %{kind: "echo"} = line}}, 5_000
    assert line.figures["own_frames"] >= 6
    assert line.figures["estimate"] > 0
    assert line.figures["loudest"] > 0

    # And the turn ended as a turn ends, in listening, with no second utterance
    # opened on the echo (TURN-16).
    assert_receive {:voice, {:state, :listening}}, 5_000
  end

  # TURN-17: the gate is not half-duplex — a voice over the reply is heard over
  # its own echo, and interrupts it.
  test "a voice over the reply is still a barge-in (TURN-17)" do
    {id, _pid} = start_call(llm: [deltas: ["One."]], tts: [audio: TestAudio.tone(400)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 2_000

    # The reply's own frames first, so the gate has heard its playout come back
    # and measured what it costs...
    TestAudio.feed(id, played(4), 20)
    refute_receive {:voice, {:interrupted, _}}, 100

    # ...and then a voice louder than that, which is the user's.
    TestAudio.feed(id, TestAudio.barge_in(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 1_000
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

    # Louder than the reply's own audio, which is what barge-in means once the
    # call judges its playout against what comes back (TURN-16, TURN-17).
    TestAudio.feed(id, TestAudio.barge_in(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 500
    refute_receive {:voice, {:final, _}}, 300
  end

  test "a call whose stage has no key says so and carries on (PROV-7, PIPE-7)" do
    id = "call-nokey-#{System.unique_integer([:positive])}"

    {:ok, _pid} = call(id, stt: [provider: VoiceAssistant.Speech.STT.Groq, api_key: nil])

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
    {:ok, _pid} = call(id, pre_roll_ms: 100)
    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(20))
    TestAudio.feed(id, TestAudio.silence(40))
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # 60 ms of speech and the 100 ms silence window would be this much; the tone
    # and the quiet that came before the confirmation are on top of it.
    assert final_audio_ms() > 160
  end

  # TURN-11: speech that never grows past the minimum is dropped — no final, no
  # transcript, and the call does not move.
  test "an utterance too short to transcribe leaves no transcript (TURN-11)" do
    id = "call-short-#{System.unique_integer([:positive])}"

    {:ok, _pid} = call(id, min_utterance_ms: 200)

    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{text: "discarded, 60 ms of speech"}}}, 500
    refute_receive {:voice, {:final, _}}, 200
    refute_receive {:voice, {:state, :thinking}}, 100
    assert Call.state(id) == :listening
  end

  # TURN-12: what is held between two utterances is the pre-roll and, in front of
  # it, the frames the detector did not call silence — so a word too short for
  # the confirmation is still the next utterance's first audio.
  test "a word the confirmation missed is held until the next utterance (TURN-12)" do
    id = "call-hold-#{System.unique_integer([:positive])}"

    {:ok, _pid} = call(id)
    on_exit(fn -> Call.close(id) end)

    # A word of 100 ms loud enough to be more than silence (:end_threshold, 0.02)
    # and too quiet to be speech (:speech_threshold, 0.045), then 100 ms of
    # silence, then a tone that confirms an onset, then the window that ends the
    # utterance.
    TestAudio.feed(id, TestAudio.tone(100, 1500))
    TestAudio.feed(id, TestAudio.silence(100))
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # 14 frames of 20 ms: the word's five, the 60 ms of pre-roll, the 40 ms of
    # confirmation, the rest of the tone, and the four frames of the silence
    # window before the one that ends it. The pre-roll alone would be 180 ms, and
    # the word would be in neither utterance.
    assert final_audio_ms() == 280
  end

  # TURN-12: what is held between two utterances is bounded too — a room whose
  # level sits between the two thresholds cannot grow a quiet call's audio.
  test "the audio held between two utterances is bounded (TURN-12)" do
    id = "call-hold-cap-#{System.unique_integer([:positive])}"

    {:ok, _pid} = call(id)
    on_exit(fn -> Call.close(id) end)

    # 400 ms of a hum loud enough to be more than silence (:end_threshold) and too
    # quiet to be speech (:speech_threshold), then a tone that confirms an onset,
    # then the window that ends the utterance.
    TestAudio.feed(id, TestAudio.tone(400, 1500))
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # 16 frames of 20 ms: the 200 ms of hum the hold keeps and no more, the 40 ms
    # of confirmation, the rest of the tone, and the four frames of the silence
    # window before the one that ends it. Holding the hum without a bound would
    # carry all 400 ms of it.
    assert final_audio_ms() == 320
  end

  # TURN-3: a clause break is not the end of a turn. The recorded sample's own
  # pauses are longer than the suite's window, so it is fed at the shipped one
  # (config/config.exs): the whole clip is one utterance, not three.
  test "the recorded sample is one utterance at the shipped window (TURN-3)" do
    %{audio: audio} = Fixtures.load("jfk")
    id = "call-jfk-#{System.unique_integer([:positive])}"

    {:ok, _pid} =
      call(id,
        voice: [
          vad: [
            provider: VoiceAssistant.VAD.Energy,
            speech_threshold: 0.045,
            end_threshold: 0.02,
            silence_ms: 1200,
            onset_confirm_ms: 120
          ],
          pre_roll_ms: 300,
          min_utterance_ms: 240,
          hold_ms: 1000
        ]
      )

    on_exit(fn -> Call.close(id) end)

    TestAudio.feed(id, audio)
    # The user goes quiet at the end of the clip, and the window that ends the
    # utterance has to be waited out: the clip's last frame is speech.
    TestAudio.feed(id, TestAudio.silence(1300))

    # The stage is asked about the clip and the end of it, in one request. Cut at
    # the sample's own pauses it would be the first 2.7 s of an 11 s sentence.
    ms = final_audio_ms()
    assert ms > 11_000
    assert ms < 12_400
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

    # PIPE-3, PIPE-4, LOG-1, LOG-7: the reply's own lines, in the order the
    # reply happens — the model's delta, the clause it was cut into, and the
    # clause spoken with the length of audio it produced — and all of them
    # after the transcript they answer.
    kinds = Enum.map(lines, & &1.kind)
    reply_at = Enum.find_index(kinds, &(&1 == "reply"))
    clause_at = Enum.find_index(kinds, &(&1 == "clause"))

    assert reply_at > index_of(texts, "close")
    assert clause_at > reply_at
    assert Enum.any?(lines, &(&1.kind == "tts" and &1.text =~ ~r/^spoken ".+", \d+ bytes$/))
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

  # LOG-8, LOG-9: a line says which part of the call its event came from, and
  # carries the figures that event is about as the numbers they are rather than
  # as text a page would have to parse.
  test "a line carries its source and its figures (LOG-8, LOG-9)" do
    flush_voice()
    {id, _pid} = start_stt_call(model: "fake-whisper")

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    lines = log_lines()

    # A source per part of the call that spoke: the detector decided, the stage
    # transcribed, the model answered, the voice spoke and the call moved
    # (LOG-8).
    sources = lines |> Enum.map(& &1.source) |> Enum.uniq() |> Enum.sort()
    assert sources == ["call", "detector", "llm", "stt", "tts"]

    # And a figure is a key that is a string and a value that is the number the
    # event's figure is: what lets a page plot one rather than parse it (LOG-9).
    for %{source: source, figures: figures} <- lines do
      assert is_binary(source) and source != ""
      assert is_map(figures)

      assert Enum.all?(figures, fn {key, value} ->
               is_binary(key) and (is_number(value) or is_binary(value))
             end)
    end

    # The onset line's level is the float the detector measured, not the
    # three-decimal string its text carries (LOG-3, LOG-9).
    onset = figures_of(lines, "speech", &(&1["event"] == "start"))
    assert %{"event" => "start", "level" => level} = onset
    assert is_float(level) and level > 0.0

    # A state line's `to` is a string ...
    assert %{"to" => "listening"} = figures_of(lines, "state", &(&1["to"] == "listening"))

    # ... a stage's request carries the audio it was sent as an integer, with the
    # provider and the model that stage was started with (PROV-6, LOG-9) ...
    request = figures_of(lines, "stt", &(&1["request"] == "final"))

    assert %{
             "request" => "final",
             "audio_ms" => audio_ms,
             "provider" => provider,
             "model" => "fake-whisper"
           } = request

    assert is_integer(audio_ms) and audio_ms > 0
    assert provider == inspect(FakeSTT)

    # ... and a spoken clause carries its length, the audio it produced in bytes
    # and that in milliseconds, 32 bytes to the millisecond at 16 kHz PCM16.
    spoken = figures_of(lines, "tts", &(&1["bytes"] != nil))
    assert %{"characters" => characters, "bytes" => bytes, "audio_ms" => ms} = spoken
    assert is_integer(characters) and characters > 0
    assert is_integer(bytes) and bytes > 0
    assert ms == div(bytes, 32)

    # A line whose event has no figures carries none (LOG-9): a turn with no
    # audio to time has no time to first audio.
    {silent, _pid} = start_call(stages: [:llm])

    Call.text(silent, "hello")

    assert_receive {:voice, {:log, %{kind: "timing", text: "no first audio", figures: figures}}},
                   2_000

    assert figures == %{}
  end

  # LAB-30: a request's own line says which utterance's audio it was given, and
  # the capture of that utterance says which utterance it is — which is what puts
  # the two together, so a page can play a request's own audio back (LAB-31).
  test "a request's line and the capture name the same utterance (LAB-30)" do
    flush_voice()
    {id, _pid} = start_call(capture: true, stt: [model: "fake-whisper"])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # The utterance's audio, as the page that asked for it is given it (LAB-13),
    # and it is the call's first utterance.
    assert_receive {:voice, {:capture, %{utterance: 1, ms: ms} = capture}}, 2_000
    assert byte_size(capture.audio) > 0

    # Every request that utterance's stage made of it names it, and was given no
    # more audio than the capture holds: the stage's buffer only grows, so a
    # request is a prefix of its utterance (PROV-2).
    requests = log_lines() |> Enum.filter(&(&1.source == "stt" and &1.figures["audio_ms"]))
    assert requests != []
    assert Enum.all?(requests, &(&1.figures["utterance"] == 1))
    assert Enum.all?(requests, &(&1.figures["audio_ms"] <= ms))

    # A second utterance is a second number, so a request's line and a capture
    # cannot be put together across utterances.
    TestAudio.feed(id, TestAudio.barge_in(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:capture, %{utterance: 2}}}, 2_000
  end

  # LAB-24: one sample per `:trace_sample_ms` of the audio the call received —
  # the loudest level of the frames the window covers, how many frames that is,
  # and when its first frame arrived — and none at all for a page that did not
  # ask (LAB-9, LAB-14).
  test "the level samples cover the audio the page asked about (LAB-24)" do
    {id, _pid} = start_call(levels: true)

    # 100 ms frames, which the transport allows (XPORT-2): the window is counted
    # from each frame's own length, so one frame is one window and not the four
    # a configured frame size would make of it.
    TestAudio.feed(id, TestAudio.tone(100), 100)

    assert_receive {:voice, {:levels, %{samples: [%{at: loud_at, level: level, frames: 1}]}}}, 500
    assert is_integer(loud_at) and loud_at >= 0
    assert level > 0.0

    # A window of silence is a sample too, and its level is the silence's.
    TestAudio.feed(id, TestAudio.silence(100), 100)

    assert_receive {:voice, {:levels, %{samples: [%{at: quiet_at, level: level, frames: 1}]}}},
                   500

    assert level == 0.0
    assert quiet_at >= loud_at

    # A call whose page did not ask for the levels is sent none of them.
    {silent, _pid} = start_call([])

    TestAudio.feed(silent, TestAudio.tone(60))
    TestAudio.feed(silent, TestAudio.silence(120))

    assert_receive {:voice, {:timing, _ms}}, 2_000
    refute_received {:voice, {:levels, _}}
  end

  # LAB-29: a call that was asked for the levels of its inbound audio sends
  # them, and nothing on the audio path waits on them — the outbound audio keeps
  # flowing while the samples arrive (LOG-4, LAT-1, LAT-2).
  test "the level samples arrive while the outbound audio keeps flowing (LAB-29)" do
    {id, _pid} = start_call(levels: true)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # 180 ms of audio in 20 ms frames: the first 100 ms is one sample of the five
    # frames it covers, with the tone's loudest level.
    assert_receive {:voice, {:levels, %{samples: [%{at: at, level: level, frames: 5}]}}}, 500
    assert is_integer(at) and at >= 0
    assert is_number(level) and level > 0.0

    assert_receive {:voice, {:audio, frame}}, 1000
    assert byte_size(frame) > 0
    assert_receive {:voice, {:log, %{kind: "timing", text: text}}}, 2000
    assert text =~ "to first audio"
  end

  ## the reply

  # PIPE-3, PIPE-9: the turn's transcript is what the model is asked, and the
  # assistant's own instructions go with it.
  test "the model is asked with the turn's transcript (PIPE-9)" do
    {id, _pid} = start_call(llm: [notify: self()])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert [%{role: "system", content: system}, %{role: "user", content: transcript}] = messages
    assert system =~ "voice assistant"
    assert transcript =~ "heard"
  end

  # PIPE-3, PIPE-4: the reply's text reaches the page as it is written, and each
  # clause of it reaches the page as it is cut and spoken, with the audio it
  # produced.
  test "the reply is cut into clauses and spoken as it arrives (PIPE-3, PIPE-4)" do
    {id, _pid} =
      start_call(
        llm: [deltas: ["Hello there. ", "How are you?"]],
        tts: [audio: TestAudio.tone(200)]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:reply, %{text: "Hello there. "}}}, 2_000
    assert_receive {:voice, {:reply, %{text: "How are you?"}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("Hello there.")}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "tts", text: spoken}}}, 2_000
    assert spoken =~ ~s(spoken "Hello there.")
    assert spoken =~ ~r/\d+ bytes$/
    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("How are you?")}}}, 3_000
    assert_receive {:voice, {:log, %{kind: "timing"}}}, 5_000
  end

  # PROV-16, VIEW-2, PIPE-11, CONV-13, REC-15: what the model reasons is the
  # page's own message for the turn and the session's own line — one line of the
  # transcript and one of the call's record — while it is never the reply: no
  # clause is cut from it and nothing of it is spoken.
  test "the model's reasoning reaches the page and the session, and is never spoken (PROV-16, VIEW-2, PIPE-11, CONV-13, REC-15)" do
    session = Session.begin()

    {id, _pid} =
      start_call(
        session: session,
        llm: [reasoning: ["the tower is 330", " m"], deltas: ["It is 330 m."]],
        tts: [audio: TestAudio.tone(200)]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # VIEW-2: the reasoning reaches the page piece by piece, as the model thinks
    # it, and the reply it gives is a message of its own.
    assert_receive {:voice, {:reasoning, %{text: "the tower is 330"}}}, 2_000
    assert_receive {:voice, {:reasoning, %{text: " m"}}}, 2_000
    assert_receive {:voice, {:reply, %{text: "It is 330 m."}}}, 2_000

    # PIPE-11: the reply's own words are the only clause cut and the only one
    # spoken, so nothing the model thought is heard.
    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("It is 330 m.")}}}, 3_000
    refute_receive {:voice, {:log, %{kind: "clause", text: "the tower" <> _}}}, 300

    # CONV-13: one line of the turn, holding what the model thought, written
    # before the reply's own lines and never part of what it is asked next
    # (CONV-4).
    lines = await_lines(session)
    kinds = Enum.map(lines, & &1["kind"])
    reasoning_at = Enum.find_index(kinds, &(&1 == "reasoning"))
    assert reasoning_at, "the transcript holds no reasoning line: #{inspect(lines)}"
    assert reasoning_at < Enum.find_index(kinds, &(&1 == "reply"))

    assert Enum.find(lines, &(&1["kind"] == "reasoning"))["text"] == "the tower is 330 m"

    # REC-15: and the call's record keeps it, as the line of the event it was.
    recorded =
      await_record(session, id, fn recorded ->
        Enum.any?(recorded, &(&1["kind"] == "reasoning"))
      end)

    assert Enum.find(recorded, &(&1["kind"] == "reasoning"))["text"] == "the tower is 330 m"
  end

  # REC-16: a call that ends says so, as the last line of its record, with the
  # reason it ended and how many turns it had — so a record read back has an end
  # as well as a start, and the page can show the lines that came after the last
  # turn as the call's own (VIEW-4).
  test "a call that ends writes its end as the record's last line (REC-16)" do
    session = Session.begin()

    {id, _pid} =
      start_call(session: session, llm: [deltas: ["a reply"]], tts: [audio: TestAudio.tone(200)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:reply, %{text: "a reply"}}}, 2_000
    assert_receive {:voice, {:state, :idle}}, 3_000

    Call.close(id)

    recorded =
      await_record(session, id, fn recorded ->
        Enum.any?(recorded, &(&1["kind"] == "call_end"))
      end)

    assert %{"source" => "call", "kind" => "call_end", "figures" => %{"turns" => 1}} =
             List.last(recorded)

    assert is_binary(List.last(recorded)["text"])
  end

  # CONV-4, CONV-13: a model that thinks silently writes no reasoning line, and  # CONV-4, CONV-13: a model that thinks silently writes no reasoning line, and
  # the transcript of its turn is what it always was.
  test "a turn with no reasoning writes no reasoning line (CONV-13)" do
    session = Session.begin()

    {id, _pid} =
      start_call(session: session, llm: [deltas: ["a reply"]], tts: [audio: TestAudio.tone(200)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:reply, %{text: "a reply"}}}, 2_000

    lines = await_lines(session)
    assert Enum.any?(lines, &(&1["kind"] == "reply"))
    refute Enum.any?(lines, &(&1["kind"] == "reasoning"))
  end

  # PIPE-4: the first clause is spoken while the rest of the reply is still
  # being written — here with a model that never finishes writing it, so the
  # audio cannot have waited for the stream to end.
  test "the first clause's audio arrives before the model's stream ends (PIPE-4)" do
    {id, _pid} = start_call(llm: [deltas: ["Hello there. "], never: true])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("Hello there.")}}}, 2_000
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert Call.state(id) == :speaking
  end

  # LAT-3: the silence between two clauses of one reply stays under
  # `:clause_gap_ms`. The frames the socket is given are the reply's audio, one
  # per frame interval, so the longest gap between two of them is the longest
  # silence in the reply.
  test "the silence between two clauses stays under :clause_gap_ms (LAT-3)" do
    {id, _pid} =
      start_call(llm: [deltas: ["One. ", "Two. ", "Three."]], tts: [audio: TestAudio.tone(200)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    times = frame_times([], 3_000)
    assert length(times) >= 20

    gap =
      times
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [at, next] -> next - at end)
      |> Enum.max()

    budget = Keyword.get(voice_settings(), :clause_gap_ms, 500)
    assert gap < budget, "the longest silence between two clauses was #{gap} ms"
  end

  # XPORT-9: the frames of a clause leave the socket at the rate they play. A
  # run begins with `:playout_lead_ms` of them at once — the lead the page plays
  # from — and behind that one frame interval apart, against the frame's own
  # deadline rather than the moment its timer fired, so the run takes the length
  # of the audio and not a millisecond more for every timer that fired late.
  test "the frames of a clause leave the socket at the rate they play (XPORT-9)" do
    {id, _pid} = start_call(llm: [deltas: ["One."]], tts: [audio: TestAudio.tone(1_000)])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    times = frame_times([], 500)
    frame_ms = Keyword.get(voice_settings(), :frame_ms, 20)
    lead = Keyword.get(voice_settings(), :playout_lead_ms, 60)

    assert length(times) >= div(1_000, frame_ms),
           "a second of audio should be #{div(1_000, frame_ms)} frames"

    # The run's lead: the frames a lead covers are due before they are written,
    # so they go out together and the page has the lead in hand to play from.
    assert Enum.at(times, 1) - hd(times) <= div(frame_ms, 2),
           "the run did not begin with its lead"

    # A second of audio written against its own deadlines: the audio's length,
    # less the lead, and no more than a frame of lateness at the end of it.
    span = List.last(times) - hd(times)

    assert span <= length(times) * frame_ms - div(lead, 2),
           "a second of audio took #{span} ms to write out"
  end

  # PIPE-2, PIPE-6: the turn runs in a process of its own, and a barge-in takes
  # it and the stages under it with it — the reply stops where it was, and
  # nothing asks a vendor for the clause after the one in flight.
  test "a barge-in mid-reply stops the reply's clauses and its audio (PIPE-2, PIPE-6)" do
    {id, _pid} =
      start_call(
        llm: [deltas: ["One. Two. Three. Four. Five. Six. Seven. Eight."], notify: self()],
        tts: [audio: TestAudio.tone(500)]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _frame}}, 2_000

    # The request the model's stream has in flight (PIPE-6): a barge-in closes
    # the stream, and the stream takes its request with it.
    assert_receive {:fake_llm, {:request, _messages, request}}, 2_000
    ref = Process.monitor(request)

    # Everything the socket has already been sent, so that what follows is what
    # the barge-in caused.
    flush_voice()

    TestAudio.feed(id, TestAudio.barge_in(60))

    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 1_000
    assert_receive {:voice, {:log, %{kind: "state", text: "listening"}}}, 1_000
    assert Call.state(id) == :listening

    assert_receive {:DOWN, ^ref, :process, ^request, _reason}, 1_000

    # Frames the clause in flight had already written are the barge-in's, not
    # something a live utterance produced afterwards: they are drained here, so
    # that what is refuted below is what a stream still running would have sent
    # (PIPE-6). Draining before the barge-in would leave the race in place — a
    # frame already in the call's mailbox is forwarded and read as audio that
    # outlived the interruption.
    flush_voice()

    refute_receive {:voice, {:audio, _frame}}, 300
    refute_receive {:voice, {:log, %{kind: "clause"}}}, 300
  end

  # PIPE-7: a model that failed ends the utterance and not the call, and the
  # assistant says so through synthesis.
  test "a model that failed is said out loud and the call carries on (PIPE-7)" do
    {id, _pid} = start_call(llm: [error: :boom])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:error, {:llm, :boom}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "clause", text: text}}}, 2_000
    assert text =~ "Sorry"
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # PIPE-7: a synthesis that failed is said out loud by nothing — the call has
  # no voice left — and it is still a call.
  test "a synthesis that failed leaves the call listening (PIPE-7)" do
    # A voice that cannot speak the clause: the failure reaches the call, the
    # utterance is over, and there is no voice left to say so with.
    {id, _pid} = start_call(tts: [reply: fn _text, _settings, _sink -> {:error, :boom} end])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:error, {:tts, :boom}}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # LAT-4: a stage over its own budget is measured and logged as a violation,
  # and nothing else happens — the utterance is still completed.
  test "a stage over its budget is logged and the call carries on (LAT-4)" do
    # A budget no stage can be under, so that this call is measurably over one.
    {id, _pid} = start_call(voice: [llm_budget_ms: -1])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{kind: "violation", text: text}}}, 2_000
    assert text =~ "llm over budget"
    assert text =~ "utterance 1"
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # LAT-9: the budget a stage is held to is the share its own provider declares,
  # so a call is over it with nothing configured: the number travels with the
  # provider and not with the machine.
  test "a stage's budget is the share its provider declares (LAT-9)" do
    {id, _pid} = start_call(llm: [provider: VoiceAssistant.CallTest.BudgetLLM])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{kind: "violation", text: text}}}, 2_000
    assert text =~ "llm over budget"
    assert text =~ "budget -1 ms"
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # LAT-9: what `:voice` names replaces the share the provider declares — the
  # same call, held to a number of its own.
  test "a budget named in :voice replaces the provider's own (LAT-9)" do
    {id, _pid} =
      start_call(
        llm: [provider: VoiceAssistant.CallTest.BudgetLLM],
        voice: [llm_budget_ms: 60_000]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # The provider declares -1 ms, so a call with no violation is a call the
    # configured budget decided.
    refute_receive {:voice, {:log, %{kind: "violation", text: _}}}, 500
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # PIPE-3: a call whose reply has no model in it says the transcript itself.
  test "a call with no model in its reply speaks the transcript (PIPE-3)" do
    {id, _pid} = start_call(stages: [:stt, :tts], llm: [notify: self()])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:log, %{kind: "clause", text: text}}}, 2_000
    assert text =~ "heard"
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
    refute_received {:fake_llm, _request}
  end

  # LAB-1: a call runs only the stages it names, and a call that names none runs
  # its detection and nothing else — no stage is opened, and nothing crashes.
  test "a call with no stages runs without one (LAB-1)" do
    {id, _pid} = start_call(stages: [])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    refute_receive {:fake_llm, _request}, 300
    refute_receive {:voice, {:audio, _frame}}, 0
    refute_receive {:voice, {:log, %{kind: "stt"}}}, 0
    assert Call.state(id) == :listening
  end

  # LAB-1, LAB-3: a call whose stages are the model alone is asked the turn and
  # has no voice to say the answer with.
  test "a call with only the model answers a text turn without audio (LAB-1, LAB-3)" do
    {id, _pid} = start_call(stages: [:llm], llm: [notify: self()])

    Call.text(id, "what time is it?")

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert [%{role: "system"}, %{role: "user", content: "what time is it?"}] = messages
    assert_receive {:voice, {:reply, %{text: "a reply"}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("a reply")}}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 2_000
    assert Call.state(id) == :listening
    refute_received {:voice, {:audio, _frame}}
  end

  # LAB-1, LAB-3: a call whose stages are the voice alone speaks the text it is
  # given, with no model and nothing transcribed.
  test "a call with only synthesis speaks the text it is given (LAB-1, LAB-3)" do
    {id, _pid} = start_call(stages: [:tts], llm: [notify: self()])

    Call.text(id, "say this")

    assert_receive {:voice, {:log, %{kind: "clause", text: ~s("say this")}}}, 2_000
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
    refute_received {:fake_llm, _request}
  end

  # PIPE-9, LOG-1, LOG-7: a tool call the model asked for is logged and reaches
  # the page, and the turn ends where the model's own stream ended it.
  test "a tool call the model asks for is logged and reaches the page (PIPE-9)" do
    call = %{id: "call_1", name: "get_time", arguments: "{}"}
    {id, _pid} = start_call(llm: [tool_call: call])

    Call.text(id, "what time is it?")

    assert_receive {:voice, {:tool, %{name: "get_time", arguments: "{}"}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "tool", text: "call get_time"}}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # PIPE-9, TOOL-1: the clock is offered to the model, the model asks for it,
  # the request that follows carries what it answered, and the reply the model
  # writes once it has it is spoken.
  test "the model asks for the clock, and its result is what the next request carries (PIPE-9, TOOL-1)" do
    {id, _pid} =
      start_call(
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "get_time", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["It is noon."],
          notify: self()
        ]
      )

    Call.text(id, "what time is it?")

    assert_receive {:fake_llm, {:request, first, _task}}, 2_000
    assert [%{role: "system"}, %{role: "user", content: "what time is it?"}] = first

    # The next request carries the call the model made and, as a message of its
    # own, what the clock answered (PIPE-9).
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000

    assert [%{role: "assistant", tool_calls: [asked]}, %{role: "tool", content: content}] =
             Enum.take(messages, -2)

    assert asked.function.name == "get_time"
    assert asked.id == "call_1"
    assert content =~ "It is"

    # The call is logged, what the tool took is measured (LAT-4), and the reply
    # is spoken (LOG-1, PIPE-9).
    assert_receive {:voice, {:log, %{kind: "tool", text: "call get_time"}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "tool", text: result}}}, 2_000
    assert result =~ "result get_time"
    assert_receive {:voice, {:log, %{kind: "clause", text: spoken}}}, 2_000
    assert spoken =~ "It is noon."
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # TOOL-5, PIPE-9: a tool that runs past its deadline is answered to the model
  # as a timeout, the assistant says so in speech rather than leaving the user in
  # silence while the turn goes on, and the turn still ends with a reply.
  test "a tool that times out is answered as a timeout, and the assistant says so (TOOL-5)" do
    {id, _pid} =
      start_call(
        tools: [
          granted: ["test:tool"],
          tools: [TestTool],
          tool_timeout_ms: 100,
          notify: self(),
          never: true
        ],
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["I could not look that up."],
          notify: self()
        ]
      )

    Call.text(id, "look that up")

    # The tool ran, and the deadline stopped it: nothing on the reply's path
    # waits for a tool.
    assert_receive {:tool_run, %{pid: tool_pid}}, 2_000
    ref = Process.monitor(tool_pid)
    assert_receive {:DOWN, ^ref, :process, ^tool_pid, :killed}, 2_000

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "tool", content: content} = List.last(messages)
    assert content =~ "test_tool timed out after"

    # The assistant says so in speech, and the turn ends with the model's reply
    # to the timeout (TOOL-5, PIPE-9).
    assert_receive {:voice, {:log, %{kind: "clause", text: spoken}}}, 2_000
    assert spoken =~ "too long"
    assert_receive {:voice, {:log, %{kind: "clause", text: reply}}}, 2_000
    assert reply =~ "I could not look that up."
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # PIPE-9, CONV-4, CONV-7: the conversation is built for each turn — the prompt,
  # what the session has said so far, and this turn's transcript.
  test "each turn's request carries the prompt, the session and this turn (PIPE-9, CONV-4, CONV-7)" do
    {id, _pid} = start_call(llm: [notify: self()])

    Call.text(id, "first turn")
    assert_receive {:fake_llm, {:request, first, _task}}, 2_000
    assert [%{role: "system"}, %{role: "user", content: "first turn"}] = first
    assert_receive {:voice, {:timing, _ms}}, 5_000

    Call.text(id, "second turn")
    assert_receive {:fake_llm, {:request, second, _task}}, 2_000
    assert [%{role: "system"}, %{role: "user", content: "first turn"}, reply | _rest] = second
    assert %{role: "assistant"} = reply
    assert List.last(second) == %{role: "user", content: "second turn"}
  end

  ## a message that is typed (specs/turn-taking.md, TURN)

  # TURN-19, CONV-11: a message the user typed is a turn of its own — the model
  # is asked with the text itself, with no speech detected and nothing
  # transcribed — and the line it leaves says it was typed rather than spoken.
  test "a typed message is a turn whose transcript is what was typed (TURN-19, CONV-11)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session, llm: [notify: self()])

    Call.text(id, "typed, not spoken")

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "user", content: "typed, not spoken"} = List.last(messages)

    # It is answered in speech as any turn is.
    assert_receive {:voice, {:audio, _frame}}, 2_000

    # The turn's line carries the text, and says it was typed (CONV-11).
    line = Enum.find(Session.read(session), &(&1["kind"] == "final"))
    assert line["transcript"] == "typed, not spoken"
    assert line["input"] == "typed"

    # Nothing was transcribed: no speech-to-text stage was opened for it.
    refute_receive {:voice, {:partial, _}}, 100
  end

  # TURN-20: a reply being spoken stops when a message is typed over it, and the
  # call answers the typed turn instead of finishing the first.
  test "a typed message stops a reply that is being spoken (TURN-20)" do
    # A clause long enough that the reply is still being spoken when the next
    # message arrives.
    {id, _pid} = start_call(tts: [audio: TestAudio.tone(1000)])

    Call.text(id, "first turn")
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _frame}}, 1_000

    Call.text(id, "second turn")

    # The page is told to stop its playout, naming what stopped it (XPORT-10),
    # and the call is thinking about the typed turn rather than the first.
    assert_receive {:voice, {:interrupted, %{reason: :typed}}}, 1_000
    assert_receive {:voice, {:state, :thinking}}, 1_000
  end

  # TURN-20: an utterance being collected is stopped by a typed message rather
  # than transcribed, and the call answers the message.
  test "a typed message stops an utterance being collected (TURN-20)" do
    parent = self()

    # A provider that never answers, so a final could only come from the stage
    # this message closed.
    reply = fn _, _ ->
      send(parent, {:transcribing, self()})
      receive do: (:never -> {:ok, "too late"})
    end

    {id, _pid} = start_stt_call(reply: reply)

    TestAudio.feed(id, TestAudio.tone(60))
    assert_receive {:voice, {:state, :listening}}, 500

    Call.text(id, "typed instead")

    refute_receive {:voice, {:final, _}}, 300
    assert_receive {:voice, {:state, :thinking}}, 1_000
    assert_receive {:voice, {:audio, _frame}}, 1_000
  end

  ## the call's record (specs/recording.md, REC)

  # REC-1, REC-2, REC-4, REC-5, REC-13: a call that belongs to a session leaves
  # a record of itself under its session's — every frame it was given and every
  # frame it produced, in the order they went, as the raw PCM they were.
  test "a call that belongs to a session is recorded, audio and all (REC-1, REC-2, REC-4, REC-5, REC-13)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session, llm: [notify: self()])

    fed = TestAudio.tone(60) <> TestAudio.silence(120)
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _ms}}, 5_000

    spoken = drain_audio()
    assert byte_size(spoken) > 0

    dir = Recording.dir(session, id)
    assert File.dir?(dir)
    assert File.read!(Path.join(dir, "input.pcm")) == fed
    assert File.read!(Path.join(dir, "output.pcm")) == spoken

    # REC-13: the call ends, and what it wrote is on disk.
    Call.close(id)
    assert wait_until(fn -> Call.state(id) == nil end)
    assert File.read!(Path.join(dir, "input.pcm")) == fed
    assert File.read!(Path.join(dir, "output.pcm")) == spoken
  end

  # REC-7, REC-8: an event about audio says where in the stored audio it is —
  # the input a speech-to-text request was given — and every hypothesis the
  # stage produced is written, a partial and a final alike.
  test "the record places each request's audio, and keeps every hypothesis (REC-7, REC-8)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session, llm: [notify: self()])

    # The stage asks about the audio while it is still coming in, and once more
    # when the speech ends (PROV-3): both requests are in the record, and each
    # says which of the input it was given.
    TestAudio.feed(id, TestAudio.tone(300))
    assert_receive {:voice, {:partial, _}}, 1_000

    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _ms}}, 5_000

    lines = await_record(session, id, &Enum.any?(&1, fn line -> line["kind"] == "timing" end))
    input = byte_size(File.read!(Path.join(Recording.dir(session, id), "input.pcm")))

    requests = Enum.filter(lines, &(&1["kind"] == "stt" and &1["figures"]["request"]))

    assert Enum.any?(requests, &(&1["figures"]["request"] == "partial"))
    assert Enum.any?(requests, &(&1["figures"]["request"] == "final"))

    for request <- requests do
      assert %{"input" => %{"from" => from, "to" => to}} = request["audio"]
      assert 0 <= from and from < to and to <= input
    end

    # The hypotheses themselves, as the stage said them (PROV-3, REC-8): the
    # line the page is shown, with which one it was and what it heard.
    hypotheses = Enum.filter(lines, &(&1["kind"] == "stt" and &1["figures"]["hypothesis"]))

    assert Enum.any?(hypotheses, &(&1["figures"]["hypothesis"] == "partial"))
    assert Enum.any?(hypotheses, &(&1["figures"]["hypothesis"] == "final"))
    assert Enum.all?(hypotheses, &(&1["figures"]["transcript"] =~ "heard"))
  end

  # REC-7, REC-9, REC-10, REC-11: the model's request is written with the
  # messages it was asked with, a clause with the audio it produced and where
  # that audio is, and each stage with the time it took.
  test "the record keeps the model's request, the clauses and the stage times (REC-7, REC-9, REC-10, REC-11)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session, llm: [notify: self()])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _ms}}, 5_000

    lines = await_record(session, id, &Enum.any?(&1, fn line -> line["kind"] == "timing" end))

    # REC-9: the messages the model was asked with, and REC-17: what answered
    # them — the provider, the model and the tools it offered.
    request = Enum.find(lines, &(&1["kind"] == "request"))
    assert [%{"role" => "system"}, %{"role" => "user"} | _] = request["figures"]["messages"]
    assert request["figures"]["provider"] =~ "FakeLLM"
    assert is_list(request["figures"]["tools"])

    # REC-9: what it answered with — the deltas, in order, and the clauses they
    # were cut into (LOG-2's own kinds).
    assert Enum.any?(lines, &(&1["kind"] == "reply"))
    assert Enum.any?(lines, &(&1["kind"] == "clause"))

    # REC-7, REC-10: the clause, and where its audio is in the record's output.
    clause = Enum.find(lines, &(&1["kind"] == "audio"))
    assert clause["source"] == "tts"
    assert is_binary(clause["figures"]["text"])
    assert clause["figures"]["bytes"] == 3_200

    assert %{"output" => %{"from" => from, "to" => to}} = clause["audio"]
    assert to - from == clause["figures"]["bytes"]

    output = byte_size(File.read!(Path.join(Recording.dir(session, id), "output.pcm")))
    assert to <= output

    # REC-11: each stage's measured time, and the call's time to first audio.
    stages =
      for line <- lines, line["kind"] == "timing", is_binary(line["figures"]["stage"]) do
        line["figures"]["stage"]
      end

    assert Enum.sort(Enum.uniq(stages)) == ["llm", "stt", "tts"]

    first_audio = Enum.find(lines, &(&1["source"] == "call" and &1["kind"] == "timing"))
    assert is_integer(first_audio["figures"]["first_audio_ms"])
  end

  # VIEW-16, REC-17: a call hands the page every request it makes — the whole of
  # what the model was asked with, before the answer it is asked for — and writes
  # each of them with the provider, the model and the tools it offered.
  test "the page is handed each request before its answer (VIEW-16, REC-17)" do
    session = Session.begin()

    {id, _pid} =
      start_call(
        session: session,
        tools: [granted: ["test:tool"], tools: [TestTool], notify: self()],
        llm: [
          deltas: ["Let me check. "],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["It is 12:00."]
        ]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # A turn that ran a tool was asked twice: the request, and the one that comes
    # back with the tool's result (PIPE-9).
    lines =
      await_record(session, id, fn lines ->
        Enum.count(lines, &(&1["kind"] == "request" and &1["source"] == "llm")) == 2
      end)

    sent = drain()

    requests = for {:voice, {:request, %{source: "llm"} = request}} <- sent, do: request
    assert [first, second] = requests
    # VIEW-16: every message the model was asked with, in the order it carried
    # them — the prompt the pipeline built, message by message.
    assert [%{role: "system"}, %{role: "user"} | _] = first.messages
    assert first.text == "request, #{length(first.messages)} messages"

    # REC-17: the provider, the model and the tools it offered.
    assert first.figures[:provider] =~ "FakeLLM"
    assert [%{"function" => %{"name" => "test_tool"}}] = first.figures[:tools]

    # The second request is the first plus what the tool answered (PIPE-9).
    assert Enum.any?(second.messages, &(&1[:role] == "tool" and &1[:tool_call_id] == "call_1"))

    # VIEW-16: the request reaches the page as the model is asked, before the
    # answer it is asked for.
    asked_at = Enum.find_index(sent, &match?({:voice, {:request, %{source: "llm"}}}, &1))
    answered_at = Enum.find_index(sent, &match?({:voice, {:log, %{kind: "reply"}}}, &1))
    assert asked_at < answered_at

    # And the record's own line holds the same three (REC-17).
    line = Enum.find(lines, &(&1["kind"] == "request" and &1["source"] == "llm"))
    assert [%{"role" => "system"} | _] = line["figures"]["messages"]
    assert line["figures"]["provider"] =~ "FakeLLM"
    assert [%{"function" => %{"name" => "test_tool"}}] = line["figures"]["tools"]
  end

  # SESS-5, SESS-6: the utterance trees a call starts are its own, and it takes
  # them down when it ends — an utterance still running is terminated with the
  # call rather than left transcribing into a conversation that is over.
  test "a call that ends takes the utterance it started with it (SESS-5, SESS-6)" do
    parent = self()

    reply = fn _, _ ->
      send(parent, {:transcribing, self()})
      receive do: (:never -> {:ok, "too late"})
    end

    {id, _pid} = start_stt_call(reply: reply)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:transcribing, stream}, 1_000

    ref = Process.monitor(stream)
    Call.close(id)

    assert_receive {:DOWN, ^ref, :process, ^stream, _reason}, 1_000
    assert wait_until(fn -> Call.state(id) == nil end)
  end

  # SESS-9, SESS-11, CONV-1: a call started with no session begins one, and the
  # session it began is the one it answers with.
  test "a call started with no session begins one (SESS-9, SESS-11, CONV-1)" do
    {id, _pid} = start_call([])

    session = Call.session(id)

    assert is_binary(session)
    assert Session.exists?(session)
    assert [%{"kind" => "call_start", "call" => ^id} | _] = Session.read(session)
  end

  # SESS-8, CONV-2, CONV-3, CONV-8, CONV-9: a call's events are appended to its
  # session's transcript as they happen, each with both times and its call.
  test "a call writes its events to its session's transcript (SESS-8, CONV-2, CONV-3, CONV-8, CONV-9)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session)

    Call.text(id, "hello there")
    assert_receive {:voice, {:timing, _ms}}, 5_000

    assert Call.session(id) == session

    lines = Session.read(session)
    assert [%{"kind" => "call_start", "call" => ^id} | _] = lines
    assert Enum.all?(lines, &(&1["call"] == id))

    transcript = Enum.find(lines, &(&1["kind"] == "final"))
    assert transcript["transcript"] == "hello there"
    assert is_integer(transcript["ms"]) and transcript["ms"] >= 0
    assert {:ok, _at, _offset} = DateTime.from_iso8601(transcript["at"])

    assert Enum.any?(lines, &(&1["kind"] == "reply"))
    assert Enum.any?(lines, &(&1["kind"] == "state" and &1["to"] == "thinking"))
    assert Enum.any?(lines, &(&1["kind"] == "timing"))

    # CONV-3: what is on disk is those lines, in order, one to a line — nothing
    # rewrote what was already there.
    body = File.read!(Session.transcript_path(session))
    assert body |> String.split("\n", trim: true) |> length() == length(lines)
  end

  # SESS-3: a call that ends writes its final state, with the reason.
  test "a call that ends writes its end to its session's transcript (SESS-3)" do
    session = Session.begin()
    {id, _pid} = start_call(session: session)

    Call.close(id)
    assert wait_until(fn -> Call.state(id) == nil end)

    assert %{"kind" => "call_end", "reason" => "normal"} = List.last(Session.read(session))
  end

  # SESS-10, CONV-7: a call started for a session is asked with what that session
  # said before this call — its own earlier call, and nothing of the call's own.
  test "a call continues the session it is started for (SESS-10, CONV-7)" do
    session = Session.begin()
    {first, _pid} = start_call(session: session, llm: [notify: self()])

    Call.text(first, "the first turn")
    assert_receive {:fake_llm, {:request, _, _task}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    Call.close(first)
    assert wait_until(fn -> Call.state(first) == nil end)

    {second, _pid} = start_call(session: session, llm: [notify: self()])
    Call.text(second, "the second turn")

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000

    assert [
             %{role: "system"},
             %{role: "user", content: "the first turn"},
             %{role: "assistant"},
             _rest | _
           ] = messages

    assert List.last(messages) == %{role: "user", content: "the second turn"}
  end

  # REC-1: a call that belongs to no session — a lab page's — is not recorded,
  # and no transcript of any session names it.
  test "a call that belongs to no session writes no transcript (REC-1)" do
    {id, _pid} = start_call(session: :none)

    Call.text(id, "a turn nothing keeps")
    assert_receive {:voice, {:timing, _ms}}, 5_000

    assert Call.session(id) == nil

    refute Enum.any?(Session.list(), fn session ->
             Enum.any?(Session.read(session.id), &(&1["call"] == id))
           end)
  end

  # LAB-1, LAB-3: a call that runs no reply stages is a transcription bench.
  # Text handed to it has nothing to answer with, and it stays where it is.
  test "a call with no reply stages ignores text (LAB-1, LAB-3)" do
    {id, _pid} = start_call(stages: [:stt])

    Call.text(id, "anything at all")

    refute_receive {:voice, {:state, :thinking}}, 200
    refute_receive {:voice, {:audio, _frame}}, 200
    assert Call.state(id) == :idle
  end

  # LAB-3: a turn that starts from the text box is a turn like any other: no
  # speech, nothing transcribed, and a reply spoken back.
  test "a turn from the text box replies without speech (LAB-3)" do
    {id, _pid} = start_call(llm: [notify: self()])

    Call.text(id, "what time is it?")

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert [%{role: "system"}, %{role: "user", content: "what time is it?"}] = messages
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _frame}}, 2_000
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  # Every log line of one round trip, in the order the socket received them, up
  # to the timing line that ends the utterance (LOG-1).
  # Everything the calls started so far have already sent, so that what is read
  # next belongs to the call the test is about. A message is in the mailbox
  # before the send that put it there returns, and `Call.start/3` returns after
  # the call's `init/1` has sent its first events, so there is nothing to wait
  # for here.
  # The frames the call has written, in the order it wrote them: what a speaker
  # in the same room gives back, fed straight back in (TURN-14).
  defp played(count), do: collect_played(count, [])

  defp collect_played(count, acc) when length(acc) == count,
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp collect_played(count, acc) do
    receive do
      {:voice, {:audio, frame}} -> collect_played(count, [frame | acc])
    after
      2_000 -> acc |> Enum.reverse() |> IO.iodata_to_binary()
    end
  end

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

  # The figures of the first line of the given kind that the match accepts, or a
  # failure naming the kinds that did arrive.
  defp figures_of(lines, kind, match) do
    case Enum.find(lines, &(&1.kind == kind and match.(&1.figures))) do
      nil ->
        flunk("no #{kind} line with those figures among #{inspect(Enum.map(lines, & &1.kind))}")

      %{figures: figures} ->
        figures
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

    {:ok, _pid} = call(id, stt: settings)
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

  # A call of its own, whose every stage is the tests' fake (HARNESS-5): what a
  # stage answers is its settings, so nothing here reaches a vendor and no test
  # needs a key.
  # A call's process ends rather than answering once it is closed (SESS-3), so
  # what it wrote is waited for rather than assumed.
  defp wait_until(fun, tries \\ 100)
  defp wait_until(_fun, 0), do: false

  defp wait_until(fun, tries) do
    if fun.() do
      true
    else
      Process.sleep(10)
      wait_until(fun, tries - 1)
    end
  end

  # The audio the call has sent to the socket: every frame it produced, in the
  # order it produced them (REC-4).
  defp drain_audio(frames \\ []) do
    receive do
      {:voice, {:audio, frame}} -> drain_audio([frame | frames])
      {:voice, _other} -> drain_audio(frames)
    after
      200 -> frames |> Enum.reverse() |> IO.iodata_to_binary()
    end
  end

  # The transcript's lines, waited for: the turn's lines are written as the call
  # produces them, so a test reads them once the reply is over rather than the
  # moment it arrived.
  defp await_lines(session, tries \\ 200) do
    lines = Session.read(session)

    cond do
      Enum.any?(lines, &(&1["kind"] == "reply")) -> lines
      tries == 0 -> lines
      true -> Process.sleep(5) && await_lines(session, tries - 1)
    end
  end

  defp record_lines(session, call) do
    Recording.dir(session, call)
    |> Path.join("events.ndjson")
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
  end

  # What the call has sent this process so far, in the order it sent it: how a
  # test reads two events in the order they happened rather than one at a time.
  defp drain(acc \\ []) do
    receive do
      message -> drain([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # A record is written by a process of the call's own (REC-12), so what it holds
  # is waited for rather than assumed to be there the moment the call has
  # finished a turn.
  defp await_record(session, call, fun, tries \\ 200) do
    lines = record_lines(session, call)

    cond do
      fun.(lines) -> lines
      tries == 0 -> flunk("the record never got there: #{inspect(lines)}")
      true -> Process.sleep(5) && await_record(session, call, fun, tries - 1)
    end
  end

  # A switch to the tree's local voice: a vendor, its model and its voice as a
  # lab page names them (LAB-7, VOICE-6).
  defp piper_choice do
    %{"vendor" => "Piper", "model" => "en_US-lessac-medium", "voice" => "en_US-lessac-medium"}
  end

  # The clause the call speaks next is the given provider's: what the call does
  # after a switch that did not land is speak with the one it had.
  defp assert_speaks_with(id, provider) do
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice,
                    {:log, %{kind: "tts", text: "spoken " <> _, figures: %{"provider" => spoke}}}},
                   2_000

    assert spoke == inspect(provider)
  end

  # Piper's own service standing in for it (HARNESS-6): `GET /info` says what it
  # is and `POST /synthesize` answers with a clause's audio, as
  # `python3 -m piper.http_server` does. A service that answers something else
  # than 200 is one that is not there (PIPER-6).
  defp piper_service(status \\ 200) do
    test = self()
    audio = wav(tone(50))

    fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/info"} ->
          Plug.Conn.send_resp(conn, status, "{}")

        {"POST", "/synthesize"} ->
          send(test, {:synthesize, conn.method, conn.request_path})

          conn
          |> Plug.Conn.put_resp_content_type("application/octet-stream")
          |> Plug.Conn.send_resp(200, audio)
      end
    end
  end

  defp parakeet_choice, do: %{"vendor" => "Parakeet", "model" => @parakeet}

  # The local speech service standing in for itself (SHERPA-2, PROV-17): what a
  # switch asks it is an `info` saying which recognisers it has, and what a stage
  # opened after the switch asks it is a transcript.
  defp parakeet_service(models \\ [@parakeet]) do
    fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/info"} ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, Jason.encode!(%{"asr" => %{"models" => models}}))

        {"POST", "/asr"} ->
          {:ok, _body, conn} = Plug.Conn.read_body(conn)

          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, ~s({"text": "hallo daar"}))
      end
    end
  end

  # The same service, keeping the request for as long as the test lets it, so that
  # the call can be asked something while its recogniser is being checked
  # (HEAR-14).
  defp slow_hearing_service do
    test = self()

    fn conn ->
      send(test, {:checking, self()})

      receive do
        :go ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, Jason.encode!(%{"asr" => %{"models" => [@parakeet]}}))
      after
        5_000 ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, Jason.encode!(%{"asr" => %{"models" => [@parakeet]}}))
      end
    end
  end

  # A service that keeps the request for as long as the test lets it, so that the
  # call can be asked something while its provider is being checked (VOICE-12).
  defp slow_service do
    test = self()

    fn conn ->
      send(test, {:checking, self()})

      receive do
        :go -> Plug.Conn.send_resp(conn, 200, "{}")
      after
        5_000 -> Plug.Conn.send_resp(conn, 200, "{}")
      end
    end
  end

  defp wav(pcm, rate \\ 22_050) do
    <<"RIFF", 36 + byte_size(pcm)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
      1::little-16, rate::little-32, rate * 4::little-32, 4::little-16, 16::little-16, "data",
      byte_size(pcm)::little-32>> <> pcm
  end

  defp tone(ms, rate \\ 22_050) do
    count = div(rate * ms, 1000)

    for n <- 0..(count - 1), into: <<>> do
      <<round(9_000 * :math.sin(2 * :math.pi() * 1_000 * n / rate))::signed-little-16>>
    end
  end

  defp start_call(opts) do
    id = "call-#{System.unique_integer([:positive])}"
    {:ok, pid} = call(id, opts)
    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  defp call(id, opts \\ []) do
    stages = [
      stt: Keyword.merge(FakeSTT.defaults(), Keyword.get(opts, :stt, [])),
      llm: Keyword.merge(FakeLLM.defaults(), Keyword.get(opts, :llm, [])),
      tts: Keyword.merge(FakeTTS.defaults(), Keyword.get(opts, :tts, []))
    ]

    Call.start(id, self(), Keyword.merge(opts, stages))
  end

  # A call whose speech-to-text stage is the tests' fake rather than the
  # environment's (PROV-3): what it answers is in the settings.
  defp start_stt_call(settings \\ []) do
    start_call(stt: settings)
  end

  # Every audio frame the socket is given, with the moment it arrived: what a
  # reply's silence is measured on (LAT-3).
  defp frame_times(acc, quiet_ms) do
    receive do
      {:voice, {:audio, _frame}} -> frame_times([now_ms() | acc], quiet_ms)
    after
      quiet_ms -> Enum.reverse(acc)
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp voice_settings, do: Application.get_env(:voice_assistant, :voice, [])

  # The length of audio the speech-to-text stage was asked about (PROV-3): the
  # utterance the call built, as the stage that received it counted it.
  defp final_audio_ms do
    receive do
      {:voice, {:log, %{kind: "stt", text: text}}} ->
        case Regex.run(~r/^final request, (\d+) ms of audio$/, text) do
          [_, ms] -> String.to_integer(ms)
          _ -> final_audio_ms()
        end

      {:voice, _other} ->
        final_audio_ms()
    after
      2_000 -> flunk("no final request arrived")
    end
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
end

defmodule VoiceAssistant.CallTest.BudgetLLM do
  @moduledoc false
  # A model whose stage declares a budget of its own (LAT-9): the call is held to
  # what its provider says, with nothing configured, because the number is the
  # provider's and `:voice` is the machine's.
  @behaviour VoiceAssistant.Chat.LLM

  @impl true
  def defaults, do: VoiceAssistant.FakeLLM.defaults()

  @impl true
  def open(owner, tag, messages, settings),
    do: VoiceAssistant.FakeLLM.open(owner, tag, messages, settings)

  # No reply is under a negative share, so the declaration is what the call is
  # held to whatever the fake's own timing turns out to be.
  @impl true
  def budget, do: [llm_budget_ms: -1]
end
