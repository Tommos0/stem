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
        [reply: fn _audio, settings -> send(test, {:asked, :stt, settings}) && {:ok, "heard"} end]
    )

    put_stage(:llm, FakeLLM.defaults() ++ [notify: test])

    put_stage(
      :tts,
      FakeTTS.defaults() ++
        [
          reply: fn _text, settings ->
            send(test, {:asked, :tts, settings}) && {:ok, TestAudio.tone(100)}
          end
        ]
    )

    on_exit(fn ->
      for {key, value} <- original.stages, do: restore(key, value)
      restore(:lab, original.lab)
    end)

    %{original: original}
  end

  # LAB-2, LAB-3: the six pages, the stages each runs and where its input comes
  # from.
  test "there is a page per stage and per adjacent pair (LAB-2, LAB-3)" do
    pages = Lab.pages()

    assert Enum.map(pages, & &1.stages) == [
             [],
             [:stt],
             [:stt, :llm],
             [:llm],
             [:tts],
             [:llm, :tts]
           ]

    assert Enum.map(pages, & &1.input) == [
             :microphone,
             :microphone,
             :microphone,
             :text,
             :text,
             :text
           ]

    # A route of its own and a socket under it: the page is in the path (LAB-1).
    assert Enum.map(pages, & &1.route) == Enum.map(pages, &"/lab/#{&1.id}")
    assert Enum.map(pages, & &1.socket) == Enum.map(pages, &"/lab/#{&1.id}/socket")
    assert pages |> Enum.map(& &1.id) |> Enum.uniq() |> length() == 6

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
    assert shows("stt-llm") == [:transcript, :reply]
    assert shows("llm") == [:reply]
    assert shows("tts") == [:audio]
    assert shows("llm-tts") == [:reply, :audio]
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

  # LAB-7: the tree's own configuration offers a vendor per stage, and it is the
  # vendor the stage is pointed at — which is the one a page preselects.
  test "the tree's own :lab configuration offers a vendor per stage (LAB-7)", %{
    original: original
  } do
    vendors = original.lab[:vendors]

    assert [%{name: "Groq", provider: VoiceAssistant.Speech.STT.Groq, models: stt_models}] =
             vendors.stt

    assert "whisper-large-v3-turbo" in stt_models
    assert hd(vendors.stt).provider == original.providers.stt

    assert [
             %{
               name: "OpenRouter",
               provider: VoiceAssistant.Chat.LLM.OpenRouter,
               models: llm_models
             }
           ] =
             vendors.llm

    assert "openai/gpt-4o-mini" in llm_models
    assert hd(vendors.llm).provider == original.providers.llm

    assert [
             %{
               name: "Groq",
               provider: VoiceAssistant.Speech.TTS.Groq,
               models: tts_models,
               voices: voices
             }
           ] =
             vendors.tts

    assert "canopylabs/orpheus-v1-english" in tts_models
    assert "autumn" in voices
    assert hd(vendors.tts).provider == original.providers.tts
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
