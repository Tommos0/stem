defmodule VoiceAssistant.Tools.HearingTest do
  # The call's own hearing as a tool (HEAR-8, HEAR-9, HEAR-13): what the model is
  # offered, what the call answers when it is asked to hear with another
  # recogniser, and what a call that has no hearing to change answers.
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Tools}
  alias VoiceAssistant.Speech.STT.Sherpa
  alias VoiceAssistant.Tools.Hearing

  @model "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"

  test "what the model is offered names a vendor and a model (HEAR-8)" do
    function = Hearing.schema()["function"]

    assert function["name"] == "choose_hearing"

    assert function["parameters"]["properties"] |> Map.keys() |> Enum.sort() == [
             "model",
             "vendor"
           ]

    assert Enum.sort(function["parameters"]["required"]) == ["model", "vendor"]

    # What it says it does is what HEAR-2 and HEAR-9 say it does: the rest of the
    # call, from the next utterance, and an answer to say out loud.
    assert function["description"] =~ "rest of this call"
    assert function["description"] =~ "next utterance"

    assert Hearing.capability() == "hearing:choose"

    # And the schema is the one the model is really offered, under the grant that
    # covers it (TOOL-1, HEAR-10).
    offered = Tools.offered(Tools.settings())

    assert %{"function" => %{"name" => "choose_hearing"}} =
             Enum.find(offered, &(&1["function"]["name"] == "choose_hearing"))
  end

  # HEAR-8, HEAR-9: the tool reaches the call it is given and answers with what
  # that call hears with now — a sentence the assistant says.
  test "the call it reaches hears with the recogniser it named (HEAR-8, HEAR-9)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Hearing.run(parakeet_choice(), call: pid)
    assert text == "Now hearing with Parakeet: #{@model}."

    assert %{provider: Sherpa, model: @model} = :sys.get_state(pid).stt_settings |> Map.new()
  end

  # HEAR-9: a refusal is the tool's answer rather than a failure, so that what the
  # user is told is the assistant's own speech, and the call goes on.
  test "a refused switch answers why it did not change (HEAR-9)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Hearing.run(%{"vendor" => "Nope", "model" => "m"}, call: pid)
    assert text =~ "did not change:"
    assert text =~ "is not a stt vendor"
  end

  # HEAR-13: a call that runs no speech-to-text stage has nothing to hear with,
  # and says so rather than pretending it changed.
  test "a call with no speech-to-text stage cannot switch (HEAR-13)" do
    id = "hearing-#{System.unique_integer([:positive])}"
    {:ok, pid} = Call.start(id, self(), stages: [:llm], llm: FakeLLM.defaults())
    on_exit(fn -> Call.close(id) end)

    before = :sys.get_state(pid).stt_settings

    assert {:ok, text} = Hearing.run(parakeet_choice(), call: pid)
    assert text =~ "no speech-to-text stage"

    assert :sys.get_state(pid).stt_settings == before
  end

  # The grant is what carries the call to the tool (HEAR-10): a tool run without
  # one has nothing to switch, and says that instead of raising.
  test "a tool with no call to reach answers that it has none" do
    assert {:error, :no_call} = Hearing.run(parakeet_choice(), [])
  end

  # The recogniser the tree's own configuration offers for speech to text, named
  # as a lab page names it (LAB-7, HEAR-16).
  defp parakeet_choice, do: %{"vendor" => "Parakeet", "model" => @model}

  # A running call that hears with the tests' fake, over a service standing in for
  # the local recogniser so that a switch to it can be settled here — no key and
  # no network (HARNESS-6, PROV-17).
  defp start_call do
    id = "hearing-#{System.unique_integer([:positive])}"

    {:ok, pid} =
      Call.start(id, self(),
        stages: [:stt, :llm, :tts],
        stt: FakeSTT.defaults() |> Keyword.put(:plug, parakeet_service()),
        llm: FakeLLM.defaults(),
        tts: FakeTTS.defaults()
      )

    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  # The local speech service standing in for itself (SHERPA-2, SHERPA-6): what a
  # switch asks it for is an `info` saying the model is loaded.
  defp parakeet_service do
    fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/info"} ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(
            200,
            Jason.encode!(%{"asr" => %{"models" => [@model]}, "tts" => %{"voices" => []}})
          )

        {"POST", "/asr"} ->
          {:ok, _body, conn} = Plug.Conn.read_body(conn)
          Plug.Conn.send_resp(conn, 200, ~s({"text": "hallo"}))
      end
    end
  end
end
