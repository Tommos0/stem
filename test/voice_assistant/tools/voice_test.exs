defmodule VoiceAssistant.Tools.VoiceTest do
  # The call's own voice as a tool (VOICE-6 to VOICE-8, VOICE-11): what the model
  # is offered, what the call answers when it is asked to speak with another
  # voice, and what a call that has no voice to change answers.
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Tools}
  alias VoiceAssistant.Speech.TTS.Piper
  alias VoiceAssistant.Tools.Voice

  @voice "en_US-lessac-medium"

  test "what the model is offered names a vendor, a model and a voice (VOICE-6)" do
    function = Voice.schema()["function"]

    assert function["name"] == "choose_voice"

    assert function["parameters"]["properties"] |> Map.keys() |> Enum.sort() ==
             ["model", "vendor", "voice"]

    assert Enum.sort(function["parameters"]["required"]) == ["model", "vendor"]

    # What it says it does is what VOICE-2 and VOICE-7 say it does: the rest of
    # the call, from the next sentence, and an answer to say out loud.
    assert function["description"] =~ "rest of this call"
    assert function["description"] =~ "next sentence"

    assert Voice.capability() == "voice:choose"

    # And the schema is the one the model is really offered, under the grant that
    # covers it (TOOL-1, VOICE-8).
    offered = Tools.offered(Tools.settings())

    assert %{"function" => %{"name" => "choose_voice"}} =
             Enum.find(offered, &(&1["function"]["name"] == "choose_voice"))
  end

  # VOICE-6, VOICE-7: the tool reaches the call it is given and answers with the
  # voice that call now speaks with — a sentence the assistant says.
  test "the call it reaches speaks with the voice it named (VOICE-6, VOICE-7)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Voice.run(piper_choice(), call: pid)
    assert text == "Now speaking with Piper: #{@voice}."

    assert %{provider: Piper, model: @voice, voice: @voice} =
             :sys.get_state(pid).tts_settings |> Map.new()
  end

  # VOICE-7: a refusal is the tool's answer rather than a failure, so that what
  # the user is told is the assistant's own speech, and the call goes on.
  test "a refused switch answers why it did not change (VOICE-7)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Voice.run(%{"vendor" => "Nope", "model" => "m"}, call: pid)
    assert text =~ "The voice did not change:"
    assert text =~ "is not a tts vendor"
  end

  # VOICE-11: a call that runs no synthesis stage has no voice to change, and
  # says so rather than pretending it did.
  test "a call with no synthesis stage has no voice to change (VOICE-11)" do
    id = "voice-#{System.unique_integer([:positive])}"
    {:ok, pid} = Call.start(id, self(), stages: [:stt], stt: FakeSTT.defaults())
    on_exit(fn -> Call.close(id) end)

    before = :sys.get_state(pid).tts_settings

    assert {:ok, text} = Voice.run(piper_choice(), call: pid)
    assert text =~ "no synthesis stage"

    # Nothing changed: a call with no synthesis stage has no stage to repoint.
    assert :sys.get_state(pid).tts_settings == before
  end

  # The grant is what carries the call to the tool (VOICE-6): a tool run without
  # one has nothing to switch, and says that instead of raising.
  test "a tool with no call to reach answers that it has none" do
    assert {:error, :no_call} = Voice.run(piper_choice(), [])
  end

  defp piper_choice do
    %{"vendor" => "Piper", "model" => @voice, "voice" => @voice}
  end

  # A running call whose synthesis is the tests' fake, with a service standing in
  # for piper so that a switch to it can be opened here (HARNESS-6, PROV-14).
  defp start_call do
    id = "voice-#{System.unique_integer([:positive])}"

    {:ok, pid} =
      Call.start(id, self(),
        stages: [:stt, :llm, :tts],
        stt: FakeSTT.defaults(),
        llm: FakeLLM.defaults(),
        tts: FakeTTS.defaults() |> Keyword.put(:plug, piper_service())
      )

    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  # Piper's own service standing in for it (HARNESS-6): it answers `GET /info`
  # with what it is, which is what a stage that opens checks (PIPER-6).
  defp piper_service do
    audio = wav()

    fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/info"} ->
          Plug.Conn.send_resp(conn, 200, "{}")

        {"POST", "/synthesize"} ->
          conn
          |> Plug.Conn.put_resp_content_type("application/octet-stream")
          |> Plug.Conn.send_resp(200, audio)
      end
    end
  end

  # 20 ms of piper's own rate, which is what a clause's audio is (PIPER-2).
  defp wav do
    pcm =
      for n <- 0..(div(22_050, 50) - 1), into: <<>> do
        <<round(9_000 * :math.sin(2 * :math.pi() * 1_000 * n / 22_050))::signed-little-16>>
      end

    <<"RIFF", 36 + byte_size(pcm)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
      1::little-16, 22_050::little-32, 22_050 * 4::little-32, 4::little-16, 16::little-16, "data",
      byte_size(pcm)::little-32>> <> pcm
  end
end
