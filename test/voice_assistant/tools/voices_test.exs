defmodule VoiceAssistant.Tools.VoicesTest do
  # The voices a call may speak with, as a tool (VOICE-13 to VOICE-16): what the
  # model is offered, what the answer names, and that reading it opens nothing.
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, Lab, Tools}
  alias VoiceAssistant.Speech.TTS.Piper
  alias VoiceAssistant.Tools.Voices

  @voice "en_US-lessac-medium"

  test "what the model is offered takes no argument (VOICE-13)" do
    function = Voices.schema()["function"]

    assert function["name"] == "list_voices"
    assert function["parameters"]["properties"] == %{}

    # It says what it is for: a voice to name before choosing one, and that a
    # listed voice is a choice rather than a promise (VOICE-14).
    assert function["description"] =~ "choose_voice"
    assert function["description"] =~ "refused"

    # The switch's grant covers it, since seeing what a call may speak with and
    # pointing it at one of them are the same authority (VOICE-15).
    assert Voices.capability() == "voice:choose"

    offered = Tools.offered(Tools.settings())

    assert %{"function" => %{"name" => "list_voices"}} =
             Enum.find(offered, &(&1["function"]["name"] == "list_voices"))
  end

  # VOICE-13, VOICE-14: the answer says what the call speaks with now and names
  # every vendor, model and voice configuration offers for synthesis — the list a
  # switch accepts, being the same configuration — and no other.
  test "the list is the voice now and every voice configuration offers (VOICE-13, VOICE-14)" do
    {_id, pid} = start_call()

    assert {:ok, text} = Voices.run(nil, call: pid)

    [now | vendors] = String.split(text, "\n")

    assert now == "Now speaking with Piper: #{@voice}"

    assert vendors ==
             Enum.map(Lab.pickable(:tts), fn vendor ->
               "#{vendor.name}: #{Enum.join(vendor.models, ", ")} — voices #{Enum.join(vendor.voices, ", ")}"
             end)

    # And it is the list a switch accepts: a voice it does not name is refused,
    # by the same configuration the list was drawn from (VOICE-3).
    assert {:error, message} = Call.choose_voice(pid, %{"vendor" => "Nope", "model" => "m"})
    assert message =~ "is not a tts vendor"
  end

  # VOICE-16: reading the list opens no provider and asks no vendor anything, so
  # it costs the audio path nothing. The stage's settings carry a service that
  # would say if it had been asked (HARNESS-6).
  test "the list is read without opening anything (VOICE-16)" do
    {_id, pid} = start_call()

    assert {:ok, _text} = Voices.run(nil, call: pid)

    refute_received {:request, _method, _path}
    assert :sys.get_state(pid).tts_settings[:provider] == Piper
  end

  # VOICE-15: a call that runs no synthesis stage has no voice, and says that
  # rather than the turn failing.
  test "a call with no synthesis stage has no voices to list (VOICE-15)" do
    id = "voices-#{System.unique_integer([:positive])}"
    {:ok, pid} = Call.start(id, self(), stages: [:stt], stt: FakeSTT.defaults())
    on_exit(fn -> Call.close(id) end)

    assert {:ok, text} = Voices.run(nil, call: pid)
    assert text =~ "no voices to list"
    assert text =~ "no synthesis stage"
  end

  test "a tool with no call to reach answers that it has none" do
    assert {:error, :no_call} = Voices.run(nil, [])
  end

  # A running call that speaks with a vendor configuration offers, over a service
  # standing in for piper so that nothing here needs a key or a network
  # (HARNESS-5, HARNESS-6).
  defp start_call do
    id = "voices-#{System.unique_integer([:positive])}"
    test = self()

    plug = fn conn ->
      {:ok, _body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.method, conn.request_path})

      case {conn.method, conn.request_path} do
        {"GET", "/info"} -> Plug.Conn.send_resp(conn, 200, "{}")
        {"POST", "/synthesize"} -> Plug.Conn.send_resp(conn, 200, wav())
      end
    end

    {:ok, pid} =
      Call.start(id, self(),
        stages: [:stt, :llm, :tts],
        stt: FakeSTT.defaults(),
        llm: FakeLLM.defaults(),
        # The vendor the list names as this call's own, and the service that would
        # answer if a stage were opened (VOICE-16).
        tts:
          Keyword.merge(Piper.defaults(),
            provider: Piper,
            model: @voice,
            voice: @voice,
            plug: plug
          )
      )

    on_exit(fn -> Call.close(id) end)
    {id, pid}
  end

  # 20 ms of piper's own rate: a clause's audio, which nothing here asks for
  # (PIPER-2).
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
