defmodule VoiceAssistant.LabTest do
  # The lab's configuration is global and these tests change it, so they do not
  # run beside another test (as providers_test.exs does not).
  use ExUnit.Case, async: false

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Lab, Providers, TestAudio}

  # What a test's `:lab` configuration offers: the tests' fakes, so a page driven
  # through it never reaches a vendor and no test needs a key (HARNESS-5).
  @vendors %{
    stt: [%{name: "Fake", provider: FakeSTT, models: ["fake-stt-model", "other-stt-model"]}],
    llm: [%{name: "Fake", provider: FakeLLM, models: ["fake-llm-model"]}],
    tts: [
      %{
        name: "Fake",
        provider: FakeTTS,
        models: ["fake-tts-model"],
        voices: ["fake-voice"]
      }
    ]
  }

  setup do
    test = self()

    original = %{
      lab: Application.get_env(:voice_assistant, :lab),
      stages:
        for(
          key <- [:stt, :llm, :tts],
          into: %{},
          do: {key, Application.get_env(:voice_assistant, key)}
        ),
      # What each stage is pointed at before a test's configuration replaces it.
      providers:
        for(stage <- [:stt, :llm, :tts], into: %{}, do: {stage, Providers.provider(stage)})
    }

    put_lab(@vendors)

    # The stages are the fakes, and each one says when it was asked anything and
    # with which settings, so a test can assert a stage was never opened.
    put_stage(
      :stt,
      FakeSTT.defaults() ++
        [
          reply: fn audio, settings ->
            send(test, {:asked, :stt, settings})
            # What the stage was asked about is the audio it was fed (PROV-2):
            # the page's capture is asserted against it (LAB-13).
            send(test, {:fed, :stt, audio})
            {:ok, "heard"}
          end
        ]
    )

    put_stage(:llm, FakeLLM.defaults() ++ [notify: test])

    put_stage(
      :tts,
      FakeTTS.defaults() ++
        [
          reply: fn _text, settings, sink ->
            send(test, {:asked, :tts, settings}) &&
              FakeTTS.speak(TestAudio.tone(100), settings, sink)
          end
        ]
    )

    on_exit(fn ->
      for {key, value} <- original.stages, do: restore(key, value)
      restore(:lab, original.lab)
    end)

    %{original: original}
  end

  # LAB-2, LAB-3, LAB-12, LAB-18: the pages — one per stage, one per adjacent
  # pair, the recording page and the trace page — with the stages each runs and
  # where its input comes from.
  test "there is a page per stage and per adjacent pair (LAB-2, LAB-3, LAB-12)" do
    pages = Lab.pages()

    assert Enum.map(pages, & &1.stages) == [
             [],
             [:stt],
             [:stt],
             [:stt, :llm],
             [:llm],
             [:tts],
             [:llm, :tts],
             [:stt, :llm, :tts]
           ]

    assert Enum.map(pages, & &1.input) == [
             :microphone,
             :microphone,
             :microphone,
             :microphone,
             :text,
             :text,
             :text,
             :microphone
           ]

    # A route of its own and a socket under it: the page is in the path (LAB-1).
    assert Enum.map(pages, & &1.route) == Enum.map(pages, &"/lab/#{&1.id}")
    assert Enum.map(pages, & &1.socket) == Enum.map(pages, &"/lab/#{&1.id}/socket")
    assert pages |> Enum.map(& &1.id) |> Enum.uniq() |> length() == 8

    # The recording page and the trace page ask for the audio their speech to
    # text was fed, and no other page does (LAB-12, LAB-14, LAB-18).
    assert Enum.map(pages, & &1.capture) == [false, false, true, false, false, false, false, true]
    assert Lab.page("recording").stages == [:stt]
    assert Lab.page("recording").input == :microphone

    # The trace page is the one page that runs every stage at once, takes the
    # microphone as its input, and reads the call rather than a product of it
    # (LAB-18).
    assert Lab.page("trace").stages == [:stt, :llm, :tts]
    assert Lab.page("trace").input == :microphone
    assert Lab.page("trace").trace == true
    refute Lab.page("stt").trace

    for page <- pages do
      assert Lab.page(page.id) == page
      assert Lab.page(page.route) == page
    end

    assert Lab.page("nowhere") == nil
    assert Lab.page(nil) == nil
  end

  # LAB-5: what a page shows is derived from its stages — a page cannot show a
  # stage it does not run.
  test "a page shows its own stages' products (LAB-5)" do
    assert shows("detection") == [:detection]
    assert shows("stt") == [:transcript]
    # The recording page shows the input its stage was given in front of what
    # the stage produced (LAB-13).
    assert shows("recording") == [:capture, :transcript]
    assert shows("stt-llm") == [:transcript, :reply]
    assert shows("llm") == [:reply]
    assert shows("tts") == [:audio]
    assert shows("llm-tts") == [:reply, :audio]
    assert shows("trace") == [:capture, :transcript, :reply, :audio]
  end

  # LAB-1: the stages a call is started with are the page's, and a choice cannot
  # add one.
  test "a page's stages are its own and a client cannot add one (LAB-1)" do
    assert {:ok, settings} = Lab.choice("stt", %{})
    assert settings[:stages] == [:stt]
    assert settings[:stt] == nil
    assert settings[:llm] == nil

    # A choice for a stage the page does not run is refused, not ignored: the
    # client does not get to add a stage to a page (LAB-1, LAB-8).
    assert {:error, message} =
             Lab.choice("stt", %{"llm" => %{"vendor" => "Fake", "model" => "fake-llm-model"}})

    assert message =~ "does not run"
  end

  # LAB-1: the call a page's settings start runs that page's stages and no
  # other — on the detection page no stage is opened, and neither fake is asked
  # anything.
  test "a call started with a page's settings opens no other stage (LAB-1)" do
    assert {:ok, settings} = Lab.choice("detection", %{})
    {id, _pid} = start_call(settings)

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    # The detector ran — it decided the speech had ended — and nothing else did.
    assert_receive {:voice, {:log, %{kind: "speech", text: "end" <> _}}}, 2_000
    refute_receive {:asked, :stt, _}, 100
    refute_receive {:asked, :tts, _}, 100
    refute_received {:fake_llm, _request}
    refute_receive {:voice, {:audio, _frame}}, 0
    assert Call.state(id) == :listening
  end

  # LAB-34: the call a page starts runs the machine's `:voice` settings as any
  # call does — the detector's window and each stage's declared budget among
  # them — so what a page measures is the path a call runs.
  test "a page's call runs the machine's voice settings (LAB-34)" do
    assert {:ok, settings} = Lab.choice("detection", %{})
    {id, pid} = start_call(settings)

    voice = :sys.get_state(pid).voice

    # The machine's block is the suite's own here (`config/test.exs`): the
    # window, the pre-roll and the shortest utterance it speaks in.
    assert voice[:vad][:silence_ms] == 100
    assert voice[:pre_roll_ms] == 60
    assert voice[:min_utterance_ms] == 40

    # And a budget is each stage's provider's share (LAT-9): the fakes declare
    # none, so no stage of this call is over one.
    assert voice[:stt_budget_ms] == nil
    assert voice[:tts_budget_ms] == nil
    assert Call.state(id) == :idle
  end

  # LAB-34: what the call names for itself goes over the machine's block, as it
  # does for any call.
  test "a setting a lab call names for itself goes over the machine's (LAB-34)" do
    assert {:ok, settings} = Lab.choice("detection", %{})
    {_id, pid} = start_call(Keyword.put(settings, :voice, clause_max_chars: 30))

    assert :sys.get_state(pid).voice[:clause_max_chars] == 30
  end

  # LAB-7: a page's pickers are the vendors and models configuration offers its
  # stages, and a stage with no entry offers none (PROV-6).
  test "a page's pickers are what configuration offers (LAB-7)" do
    assert [%{name: "Fake", provider: FakeSTT, models: ["fake-stt-model", "other-stt-model"]}] =
             Lab.pickable(:stt)

    assert [%{name: "Fake", provider: FakeLLM, models: ["fake-llm-model"]}] = Lab.pickable(:llm)

    assert [
             %{
               name: "Fake",
               provider: FakeTTS,
               models: ["fake-tts-model"],
               voices: ["fake-voice"]
             }
           ] =
             Lab.pickable(:tts)

    assert Lab.pickable(:detection) == []

    put_lab(%{stt: @vendors.stt})
    assert Lab.pickable(:llm) == []
  end

  # LAB-7: the tree's own configuration offers a vendor per stage, and the vendor
  # the stage is pointed at — the one a page preselects — is among them.
  test "the tree's own :lab configuration offers a vendor per stage (LAB-7)", %{
    original: original
  } do
    vendors = original.lab[:vendors]

    assert [
             %{name: "Groq", provider: VoiceAssistant.Speech.STT.Groq, models: stt_models},
             %{
               name: "Parakeet",
               provider: VoiceAssistant.Speech.STT.Sherpa,
               models: parakeet_models
             }
           ] =
             vendors.stt

    assert "whisper-large-v3-turbo" in stt_models
    assert original.providers.stt in Enum.map(vendors.stt, & &1.provider)

    # SHERPA-15: the local recogniser is offered beside the vendor, as the
    # parakeet transducer the stage is configured with.
    assert "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8" in parakeet_models

    assert [
             %{
               name: "OpenRouter",
               provider: VoiceAssistant.Chat.LLM.OpenRouter,
               models: llm_models
             }
           ] =
             vendors.llm

    assert "openai/gpt-4o-mini" in llm_models
    assert original.providers.llm in Enum.map(vendors.llm, & &1.provider)

    assert [
             %{
               name: "Groq",
               provider: VoiceAssistant.Speech.TTS.Groq,
               models: tts_models,
               voices: voices
             },
             %{
               name: "Piper",
               provider: VoiceAssistant.Speech.TTS.Piper,
               models: piper_voices,
               voices: piper_offered
             },
             %{
               name: "Sherpa",
               provider: VoiceAssistant.Speech.TTS.Sherpa,
               models: sherpa_voices,
               voices: sherpa_offered
             }
           ] =
             vendors.tts

    assert "canopylabs/orpheus-v1-english" in tts_models
    assert "autumn" in voices
    assert original.providers.tts in Enum.map(vendors.tts, & &1.provider)

    # The local voice is offered beside the vendor rather than instead of it
    # (PIPER-9), and piper's voice is its model file, so the two pickers are
    # offered the same names.
    assert "en_US-lessac-medium" in piper_voices
    assert piper_offered == piper_voices

    # The service is offered the same way (SHERPA-15): a piper voice is its model
    # file there too, so the two pickers are offered the same names.
    assert "nl_NL-alex-medium" in sherpa_voices
    assert sherpa_offered == sherpa_voices

    # And a page run on the tree's own configuration can be pointed at it: the
    # choice reaches the stage as piper, with the voice the page picked
    # (PIPER-9, LAB-7, LAB-9). The setup points the lab at the fakes, so the
    # tree's own configuration is put back for this.
    put_lab(original.lab[:vendors])

    assert {:ok, chosen} =
             Lab.choice("tts", %{
               "tts" => %{
                 "vendor" => "Piper",
                 "model" => "en_US-lessac-medium",
                 "voice" => "en_US-lessac-medium"
               }
             })

    assert chosen[:tts][:provider] == VoiceAssistant.Speech.TTS.Piper
    assert chosen[:tts][:model] == "en_US-lessac-medium"
    assert chosen[:tts][:voice] == "en_US-lessac-medium"

    # And a page can be pointed at the service the same way, recognition as well
    # as synthesis (SHERPA-15, LAB-7, LAB-9).
    assert {:ok, sherpa} =
             Lab.choice("tts", %{
               "tts" => %{
                 "vendor" => "Sherpa",
                 "model" => "nl_NL-alex-medium",
                 "voice" => "nl_NL-alex-medium"
               }
             })

    assert sherpa[:tts][:provider] == VoiceAssistant.Speech.TTS.Sherpa
    assert sherpa[:tts][:voice] == "nl_NL-alex-medium"

    assert {:ok, parakeet} =
             Lab.choice("stt", %{
               "stt" => %{
                 "vendor" => "Parakeet",
                 "model" => "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
               }
             })

    assert parakeet[:stt][:provider] == VoiceAssistant.Speech.STT.Sherpa
    assert parakeet[:stt][:model] == "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
  end

  # LAB-8: a vendor, a model, a voice or a stage configuration does not offer is
  # refused with a message naming what is wrong — and never a raise.
  test "a choice configuration does not offer is refused with a message (LAB-8)" do
    page = Lab.page("llm-tts")

    assert {:error, message} =
             Lab.choice(page, %{"llm" => %{"vendor" => "Nope", "model" => "fake-llm-model"}})

    assert message =~ ~s("Nope")
    assert message =~ "Fake"

    assert {:error, message} =
             Lab.choice(page, %{"llm" => %{"vendor" => "Fake", "model" => "nope"}})

    assert message =~ "nope"
    assert message =~ "fake-llm-model"

    assert {:error, message} = Lab.choice(page, %{"llm" => %{"vendor" => "Fake"}})
    assert message =~ "names no model"

    assert {:error, message} =
             Lab.choice(page, %{
               "tts" => %{"vendor" => "Fake", "model" => "fake-tts-model", "voice" => "nope"}
             })

    assert message =~ "nope"
    assert message =~ "fake-voice"

    # a stage the page does not run, a page that is not one, choices that are not
    # a map, a choice that is not a vendor and a model
    assert {:error, message} =
             Lab.choice(page, %{"stt" => %{"vendor" => "Fake", "model" => "fake-stt-model"}})

    assert message =~ "does not run"
    assert {:error, _message} = Lab.choice("nowhere", %{})
    assert {:error, _message} = Lab.choice(page, "nonsense")
    assert {:error, _message} = Lab.choice(page, %{"llm" => "nonsense"})
    assert {:error, _message} = Lab.choice(page, %{"llm" => %{"vendor" => "Fake", "model" => 3}})
  end

  # LAB-8: a stage configuration has no vendor for offers no choice at all.
  test "a stage with no configured vendor offers no choice (LAB-8, PROV-6)" do
    put_lab(%{stt: @vendors.stt})

    assert {:error, message} =
             Lab.choice("llm", %{"llm" => %{"vendor" => "Fake", "model" => "fake-llm-model"}})

    assert message =~ "offers no llm vendor"
  end

  # LAB-7, LAB-9: a choice becomes the settings the call is started with, and the
  # call uses that vendor — no configuration is written.
  test "a choice becomes the call's settings and changes no configuration (LAB-7, LAB-9)" do
    before = for key <- [:lab, :stt, :llm, :tts], do: Application.get_env(:voice_assistant, key)

    assert {:ok, settings} =
             Lab.choice("llm-tts", %{
               "llm" => %{"vendor" => "Fake", "model" => "fake-llm-model"},
               "tts" => %{
                 "vendor" => "Fake",
                 "model" => "fake-tts-model",
                 "voice" => "fake-voice"
               }
             })

    assert settings[:stages] == [:llm, :tts]
    assert settings[:llm][:provider] == FakeLLM
    assert settings[:llm][:model] == "fake-llm-model"
    assert settings[:tts][:provider] == FakeTTS
    assert settings[:tts][:model] == "fake-tts-model"
    assert settings[:tts][:voice] == "fake-voice"
    assert settings[:stt] == nil

    {id, _pid} = start_call(settings)
    Call.text(id, "say this")

    assert_receive {:fake_llm, {:request, _messages, _task}}, 2_000
    assert_receive {:asked, :tts, tts_settings}, 2_000
    assert tts_settings[:model] == "fake-tts-model"
    assert tts_settings[:voice] == "fake-voice"

    after_ = for key <- [:lab, :stt, :llm, :tts], do: Application.get_env(:voice_assistant, key)
    assert before == after_
  end

  # LAB-9: a choice applies to the call it started — the page picking another
  # model afterwards does not move a call already running.
  test "a choice applies to the call it started (LAB-9)" do
    assert {:ok, one} =
             Lab.choice("stt", %{"stt" => %{"vendor" => "Fake", "model" => "fake-stt-model"}})

    {id, _pid} = start_call(one)

    # The page picks another model while that call is running.
    assert {:ok, two} =
             Lab.choice("stt", %{"stt" => %{"vendor" => "Fake", "model" => "other-stt-model"}})

    assert two[:stt][:model] == "other-stt-model"

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:asked, :stt, settings}, 2_000
    assert settings[:model] == "fake-stt-model"
  end

  # LAB-13: the recording page is given what its speech to text was fed — the
  # frames the stage was handed, in the order it was handed them, with the
  # hypothesis it made of them.
  test "the recording page is given the audio speech to text was fed (LAB-13)" do
    assert {:ok, settings} = Lab.choice("recording", %{})
    {id, _pid} = start_call(settings)

    tone = TestAudio.tone(200)
    TestAudio.feed(id, tone)
    TestAudio.feed(id, TestAudio.silence(300))

    assert_receive {:voice, {:final, %{transcript: "heard"}}}, 3_000
    assert_receive {:voice, {:capture, capture}}, 1_000

    # The stage's own input and not a second recording of the room: byte for
    # byte the buffer the final request was asked about, which is the audio the
    # stage was fed, and the whole of it.
    fed = fed_audio()
    assert capture.audio in fed
    assert byte_size(capture.audio) == fed |> Enum.map(&byte_size/1) |> Enum.max()

    # 16 kHz PCM16 is 32 bytes a millisecond, so the length the page is told is
    # the length of what it was given.
    assert byte_size(capture.audio) > 0
    assert capture.ms == div(byte_size(capture.audio), 32)

    # The loudest sample in it, which is how a clipped microphone is told from a
    # very quiet one: the tone this test spoke with is 9000 of 32768.
    assert_in_delta capture.peak, 9000 / 32_768, 0.002

    assert capture.sample_rate == 16_000
    assert capture.transcript == "heard"
    assert capture.truncated == false

    # The audio the page is given is the utterance's audio, and not noise: it is
    # the tone the test fed, in it.
    assert :binary.match(capture.audio, binary_part(tone, 640, byte_size(tone) - 640)) !=
             :nomatch
  end

  # LAB-13: an utterance that was fed to the stage and then abandoned — too
  # little speech to be worth a request at all (TURN-11) — is given to the page
  # as well, with no hypothesis beside it. That is the case worth looking at
  # when a headset's audio is what the recogniser is getting wrong.
  test "an abandoned utterance's audio reaches the page with no hypothesis (LAB-13)" do
    assert {:ok, settings} = Lab.choice("recording", %{})
    {id, _pid} = start_call(settings ++ [min_utterance_ms: 200])

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(300))

    assert_receive {:voice, {:capture, capture}}, 2_000
    assert capture.transcript == nil
    assert byte_size(capture.audio) > 0
    refute_received {:voice, {:final, _final}}
  end

  # LAB-14: a capture is the page's own ask and not a client's message — the
  # recording page's call keeps the audio, and a page that asks for none is sent
  # none.
  test "only a page that asks for a capture is given one (LAB-14)" do
    assert {:ok, recording} = Lab.choice("recording", %{})
    assert recording[:capture] == true

    assert {:ok, plain} = Lab.choice("stt", %{})
    assert plain[:capture] == false

    # A client cannot ask for one, which is LAB-1's rule about stages: what a
    # page asks its call for is the page's own fact.
    assert {:error, message} = Lab.choice("stt", %{"capture" => true})
    assert message =~ "does not run the capture stage"

    {id, _pid} = start_call(plain)

    TestAudio.feed(id, TestAudio.tone(200))
    TestAudio.feed(id, TestAudio.silence(300))

    assert_receive {:voice, {:final, %{transcript: "heard"}}}, 3_000
    refute_receive {:voice, {:capture, _capture}}, 100
  end

  # LAB-17: a capture is bounded by configuration, and a section whose audio was
  # cut says so.
  test "a capture is cut at :capture_max_ms and says so (LAB-17)" do
    put_voice(capture_max_ms: 100)

    assert {:ok, settings} = Lab.choice("recording", %{})
    {id, _pid} = start_call(settings)

    TestAudio.feed(id, TestAudio.tone(200))
    TestAudio.feed(id, TestAudio.silence(300))

    assert_receive {:voice, {:capture, capture}}, 3_000

    assert capture.truncated == true
    assert byte_size(capture.audio) == div(16_000 * 2 * 100, 1000)
    assert capture.ms == 100

    # The beginning of the utterance is what it holds: the audio past the cap is
    # what was left out, not what was kept.
    longest = fed_audio() |> Enum.max_by(&byte_size/1)
    assert byte_size(longest) > byte_size(capture.audio)
    assert String.starts_with?(longest, capture.audio)
  end

  # LAB-18, LAB-24: the trace page's call is asked for both of the things a call
  # can be asked for — the audio speech to text was fed and the levels of the raw
  # input — and both are the page's own ask, so a client cannot make them
  # (LAB-14).
  test "the trace page's call is asked for the capture and for the levels (LAB-18)" do
    assert {:ok, trace} = Lab.choice("trace", %{})
    assert trace[:stages] == [:stt, :llm, :tts]
    assert trace[:capture] == true
    assert trace[:levels] == true

    # A page that is not the trace page is asked for neither.
    assert {:ok, plain} = Lab.choice("stt", %{})
    assert plain[:capture] == false
    assert plain[:levels] == false

    # A client cannot ask for the levels, which is LAB-1's rule about stages.
    assert {:error, message} = Lab.choice("stt", %{"levels" => true})
    assert message =~ "does not run"
  end

  # LAB-24: one sample per `:trace_sample_ms` of the frames the call was fed,
  # carrying the loudest level of the frames it covers and how many they are —
  # and none at all for a page that did not ask.
  test "a call sends one level sample per :trace_sample_ms of its inbound audio (LAB-24)" do
    put_voice(trace_sample_ms: 100)

    assert {:ok, settings} = Lab.choice("trace", %{})
    {id, _pid} = start_call(settings)

    # 100 ms of audio at 20 ms a frame: one sample, and the frames it covers are
    # the five that were fed.
    TestAudio.feed(id, TestAudio.tone(100))

    assert_receive {:voice, {:levels, %{samples: [sample]}}}, 1_000
    assert sample.frames == 5
    assert is_integer(sample.at) and sample.at < 100
    # The level is the frame's root-mean-square amplitude (LOG-3): the tone's
    # peak over the square root of two, not its peak.
    assert_in_delta sample.level, 9000 / 32_768 / :math.sqrt(2), 0.02

    # A call whose page did not ask sends no sample at all (LAB-24).
    assert {:ok, plain} = Lab.choice("stt", %{})
    {plain_id, _pid} = start_call(plain)

    TestAudio.feed(plain_id, TestAudio.tone(100))
    refute_receive {:voice, {:levels, _}}, 200
  end

  # Every buffer speech to text was asked about, oldest first: the partial
  # requests and then the final one, which carries the whole utterance
  # (PROV-2, LAB-13). Nothing has to wait: a capture arrives after them.
  defp fed_audio(acc \\ []) do
    receive do
      {:fed, :stt, audio} -> fed_audio([audio | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # A setting the call's own `:voice` configuration carries, restored after the
  # test (LAB-17): the cap is configuration and not the page's.
  defp put_voice(settings) do
    before = Application.get_env(:voice_assistant, :voice)
    Application.put_env(:voice_assistant, :voice, Keyword.merge(before, settings))
    on_exit(fn -> restore(:voice, before) end)
  end

  defp shows(id), do: Lab.page(id).shows

  defp start_call(settings) do
    id = "lab-#{System.unique_integer([:positive])}"
    {:ok, pid} = Call.start(id, self(), settings)
    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  defp put_lab(vendors), do: Application.put_env(:voice_assistant, :lab, vendors: vendors)
  defp put_stage(stage, settings), do: Application.put_env(:voice_assistant, stage, settings)
  defp restore(key, nil), do: Application.delete_env(:voice_assistant, key)
  defp restore(key, value), do: Application.put_env(:voice_assistant, key, value)
end
