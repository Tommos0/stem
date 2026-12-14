defmodule VoiceAssistant.Tools.HearingsTest do
  # What a call may hear with, as a tool (HEAR-15 to HEAR-18): what the model is
  # offered, what the answer names, and that reading it opens nothing.
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Lab, Tools}
  alias VoiceAssistant.Tools.Hearings

  @model "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"

  test "what the model is offered takes no argument (HEAR-15)" do
    function = Hearings.schema()["function"]

    assert function["name"] == "list_hearings"
    assert function["parameters"]["properties"] == %{}

    # It says what it is for: a recogniser to name before choosing one, and that a
    # listed provider is a choice rather than a promise (HEAR-16).
    assert function["description"] =~ "choose_hearing"
    assert function["description"] =~ "refused"

    # The switch's grant covers it, since seeing what a call may hear with and
    # pointing it at one of them are the same authority (HEAR-17).
    assert Hearings.capability() == "hearing:choose"

    offered = Tools.offered(Tools.settings())

    assert %{"function" => %{"name" => "list_hearings"}} =
             Enum.find(offered, &(&1["function"]["name"] == "list_hearings"))
  end

  # HEAR-15, HEAR-16: the answer says what the call hears with now and names every
  # vendor and model configuration offers for speech to text — the list a switch
  # accepts, being the same configuration — and no other.
  test "the list is the recogniser now and every one configuration offers (HEAR-15, HEAR-16)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Hearings.run(nil, call: pid)

    [now | vendors] = String.split(text, "\n")

    assert now == "Now hearing with Parakeet: #{@model}"

    assert vendors ==
             Enum.map(Lab.pickable(:stt), fn vendor ->
               "#{vendor.name}: #{Enum.join(vendor.models, ", ")}"
             end)

    # And it is the list a switch accepts: every vendor and model it names is a
    # choice the switch settles to that provider (HEAR-16).
    for vendor <- Lab.pickable(:stt) do
      assert {:ok, settings} =
               Lab.stage_choice(:stt, %{"vendor" => vendor.name, "model" => hd(vendor.models)})

      assert settings[:provider] == vendor.provider
      assert settings[:model] == hd(vendor.models)
    end

    # And a recogniser it does not name is refused, by the same configuration the
    # list was drawn from (HEAR-5).
    assert {:error, message} = Call.choose_hearing(pid, %{"vendor" => "Nope", "model" => "m"})
    assert message =~ "is not a stt vendor"
  end

  # HEAR-18: reading the list opens no provider and asks no vendor anything, so it
  # costs the audio path nothing. The stage's settings carry a service that would
  # say if it had been asked (HARNESS-6).
  test "the list is read without opening anything (HEAR-18)" do
    {_id, pid} = start_call()

    before = :sys.get_state(pid).stt_settings

    assert {:ok, _text} = Hearings.run(nil, call: pid)

    refute_received {:request, _method, _path}
    assert :sys.get_state(pid).stt_settings == before
  end

  # HEAR-17: a call that runs no speech-to-text stage has nothing to hear with,
  # and says that rather than the turn failing.
  test "a call with no speech-to-text stage has nothing to list (HEAR-17)" do
    id = "hearings-#{System.unique_integer([:positive])}"
    {:ok, pid} = Call.start(id, self(), stages: [:llm], llm: FakeLLM.defaults())
    on_exit(fn -> Call.close(id) end)

    assert {:ok, text} = Hearings.run(nil, call: pid)
    assert text =~ "nothing to hear with"
    assert text =~ "no speech-to-text stage"
  end

  test "a tool with no call to reach answers that it has none" do
    assert {:error, :no_call} = Hearings.run(nil, [])
  end

  # A running call that hears with the recogniser configuration offers, over a
  # service standing in for the local one so that nothing here needs a key or a
  # network, and that says if it is ever asked anything (HEAR-18, HARNESS-6).
  defp start_call do
    id = "hearings-#{System.unique_integer([:positive])}"
    test = self()

    plug = fn conn ->
      {:ok, _body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.method, conn.request_path})

      case {conn.method, conn.request_path} do
        {"GET", "/info"} ->
          Plug.Conn.send_resp(conn, 200, Jason.encode!(%{"asr" => %{"models" => [@model]}}))

        {"POST", "/asr"} ->
          Plug.Conn.send_resp(conn, 200, ~s({"text": "hallo"}))
      end
    end

    {:ok, pid} =
      Call.start(id, self(),
        stages: [:stt, :llm, :tts],
        stt:
          FakeSTT.defaults()
          |> Keyword.merge(provider: VoiceAssistant.Speech.STT.Sherpa, model: @model, plug: plug),
        llm: FakeLLM.defaults(),
        tts: FakeTTS.defaults()
      )

    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end
end
