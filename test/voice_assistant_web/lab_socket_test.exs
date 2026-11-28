defmodule VoiceAssistantWeb.LabSocketTest do
  # The lab's configuration is global and these tests change it, so they do not
  # run beside another test.
  use VoiceAssistantWeb.ConnCase, async: false

  alias VoiceAssistant.{Call, Lab, TestAudio}
  alias VoiceAssistantWeb.{Endpoint, LabSocket}

  setup do
    test = self()

    original =
      for key <- [:lab, :stt, :llm, :tts], into: %{} do
        {key, Application.get_env(:voice_assistant, key)}
      end

    # The stages are the tests' fakes, so a page driven through the socket never
    # reaches a vendor and no test needs a key (HARNESS-5).
    Application.put_env(:voice_assistant, :lab,
      vendors: %{
        stt: [%{name: "Fake", provider: VoiceAssistant.FakeSTT, models: ["fake-stt-model"]}],
        llm: [%{name: "Fake", provider: VoiceAssistant.FakeLLM, models: ["fake-llm-model"]}],
        tts: [
          %{
            name: "Fake",
            provider: VoiceAssistant.FakeTTS,
            models: ["fake-tts-model"],
            voices: ["fake-voice"]
          }
        ]
      }
    )

    Application.put_env(:voice_assistant, :stt, VoiceAssistant.FakeSTT.defaults())

    Application.put_env(
      :voice_assistant,
      :llm,
      VoiceAssistant.FakeLLM.defaults() ++ [notify: test]
    )

    Application.put_env(
      :voice_assistant,
      :tts,
      VoiceAssistant.FakeTTS.defaults() ++ [audio: TestAudio.tone(100)]
    )

    on_exit(fn ->
      for {key, value} <- original do
        if value == nil,
          do: Application.delete_env(:voice_assistant, key),
          else: Application.put_env(:voice_assistant, key, value)
      end
    end)

    :ok
  end

  # The socket is mounted with `Phoenix.Endpoint.socket/3`, and the page is in
  # the path it is mounted at, so the transport's params carry it and a lab
  # page's own route is still a route the router answers (LAB-1, LAB-10).
  test "the socket is mounted per page, and the page is in the path (LAB-1, LAB-10)" do
    assert {"/lab/:page", LabSocket, opts} =
             Enum.find(Endpoint.__sockets__(), &match?({"/lab/:page", LabSocket, _}, &1))

    # The transport's own segment is under the page, so `/lab/stt` is still a
    # page (the call page's `path: "/"` would swallow it).
    assert opts |> Keyword.fetch!(:websocket) |> Keyword.get(:path) == "/socket"

    assert %Plug.Conn{halted: true, status: 400} =
             Endpoint.socket_dispatch(build_conn(:get, "/lab/stt/socket"), [])

    assert %Plug.Conn{halted: false} = Endpoint.socket_dispatch(build_conn(:get, "/lab/stt"), [])

    # What the transport passes is the page, read before the upgrade.
    assert LabSocket.connect(%{params: %{"page" => "llm"}}) ==
             {:ok, %{page: Lab.page("llm"), call: nil}}

    assert {:error, :unknown_page} = LabSocket.connect(%{params: %{"page" => "nowhere"}})
    assert {:error, :unknown_page} = LabSocket.connect(%{})
  end

  # LAB-1, LAB-9: the page decides the call's stages and the choices reach it,
  # so a text page's turn is answered by the fake the page is configured for.
  test "a start message starts the page's call with the choices made on it (LAB-1, LAB-9)" do
    state = connect("llm")
    before = config()

    {reply, state} =
      start(state, %{
        "llm" => %{"vendor" => "Fake", "model" => "fake-llm-model"}
      })

    assert %{"type" => "started", "call_id" => id} = reply
    assert state.call == id
    on_exit(fn -> Call.close(id) end)

    assert {:ok, _state} =
             LabSocket.handle_in(
               {Jason.encode!(%{type: "text", text: "hello"}), [opcode: :text]},
               state
             )

    assert_receive {:fake_llm,
                    {:request, [%{role: "system"}, %{role: "user", content: "hello"}], _task}},
                   2_000

    # The page's stages and no others (LAB-1): the model answered, and neither
    # of the other stages was asked anything at all.
    refute_receive {:asked, :stt}, 100
    refute_receive {:asked, :tts}, 100

    # LAB-9: a choice applies to the call it started and changes no
    # configuration — it is the call's own settings.
    assert config() == before
  end

  # LAB-8: a choice configuration does not offer starts no call — the page is
  # told what is wrong with it and nothing is opened.
  test "a choice configuration does not offer starts no call (LAB-8)" do
    state = connect("stt")

    {reply, state} = start(state, %{"llm" => %{"vendor" => "Fake", "model" => "fake-llm-model"}})

    assert %{"type" => "error", "error" => message} = reply
    assert message =~ "does not run"
    assert state.call == nil

    {reply, state} = start(state, %{"stt" => %{"vendor" => "Nope", "model" => "fake-stt-model"}})
    assert %{"type" => "error", "error" => message} = reply
    assert message =~ ~s("Nope")
    assert state.call == nil
  end

  # LAB-3: a page whose first stage is detection takes audio, and audio before a
  # call is refused rather than opening one.
  test "a detection page takes audio (LAB-3)" do
    state = connect("stt")
    frame = <<0::signed-little-16>>

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_in({frame, [opcode: :binary]}, state)

    assert %{"type" => "error", "error" => "no_call"} = Jason.decode!(reply)

    {_reply, state} = start(state)
    on_exit(fn -> Call.close(state.call) end)

    assert {:ok, ^state} = LabSocket.handle_in({frame, [opcode: :binary]}, state)
  end

  # LAB-3: a page that starts at the model or the voice takes text, and neither
  # page takes the other's input.
  test "a text page takes text and not audio, and the other way round (LAB-3)" do
    {_reply, state} = start(connect("llm"))

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_in({<<0::signed-little-16>>, [opcode: :binary]}, state)

    assert %{"type" => "error", "error" => message} = Jason.decode!(reply)
    assert message =~ "takes text"

    assert {:push, {:text, reply}, _state} =
             LabSocket.handle_in(
               {Jason.encode!(%{type: "text", text: "hi"}), [opcode: :text]},
               connect("stt")
             )

    assert %{"type" => "error", "error" => message} = Jason.decode!(reply)
    assert message =~ "takes audio"
  end

  # LAB-4: only a page that runs synthesis is written audio out.
  test "a page that runs no synthesis is written no audio (LAB-4)" do
    frame = TestAudio.tone(20)

    assert {:push, {:binary, ^frame}, %{call: nil}} =
             LabSocket.handle_info({:voice, {:audio, frame}}, connect("tts"))

    assert {:push, {:binary, ^frame}, %{call: nil}} =
             LabSocket.handle_info({:voice, {:audio, frame}}, connect("llm-tts"))

    for page <- ~w(detection stt stt-llm llm) do
      assert {:ok, %{call: nil}} = LabSocket.handle_info({:voice, {:audio, frame}}, connect(page))
    end
  end

  # LAB-13, LAB-15, LAB-30: the audio a page asked for its stage to be given
  # reaches it as a control message, carrying the frames the stage was fed and
  # which utterance they are — and never as a binary frame, which is the reply's
  # audio and only a page that runs synthesis is written it (LAB-4).
  test "a capture is a control message and not an audio frame (LAB-13, LAB-15)" do
    state = connect("recording")
    audio = TestAudio.tone(60)

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_info(
               {:voice,
                {:capture,
                 %{
                   utterance: 1,
                   audio: audio,
                   ms: 60,
                   peak: 0.274,
                   sample_rate: 16_000,
                   truncated: false,
                   transcript: "heard"
                 }}},
               state
             )

    assert %{
             "type" => "capture",
             "utterance" => 1,
             "audio" => encoded,
             "ms" => 60,
             "peak" => 0.274,
             "sample_rate" => 16_000,
             "truncated" => false,
             "transcript" => "heard"
           } = Jason.decode!(reply)

    assert Base.decode64!(encoded) == audio
  end

  # LAB-5, LAB-6, LOG-2: a page is sent the call's own log and its stages'
  # events, as the call page is (XPORT-4) — one encoder for both sockets.
  test "a page is sent the log and the events (LAB-5, LAB-6, LOG-2)" do
    state = connect("detection")

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_info(
               {:voice, {:log, %{at: 42, kind: "speech", text: "start, level 0.070"}}},
               state
             )

    assert %{"type" => "log", "at" => 42, "kind" => "speech", "text" => "start, level 0.070"} =
             Jason.decode!(reply)

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_info({:voice, {:partial, %{transcript: "half a sen"}}}, state)

    assert %{"type" => "partial", "transcript" => "half a sen"} = Jason.decode!(reply)

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_info({:voice, {:reply, %{text: "Hello the"}}}, state)

    assert %{"type" => "reply", "text" => "Hello the"} = Jason.decode!(reply)

    assert {:push, {:text, _reply}, ^state} =
             LabSocket.handle_in({"not json", [opcode: :text]}, state)
  end

  # LAB-19: the trace page runs every stage at once, so the entries of every
  # source reach it — the detector's, speech to text's, the model's, the voice's
  # and the call's own — and a page that runs no model is sent no entry of one.
  test "the trace page's call runs every stage, and every source reaches it (LAB-19)" do
    {_reply, state} = start(connect("trace"))
    on_exit(fn -> Call.close(state.call) end)

    TestAudio.feed(state.call, TestAudio.tone(200))
    TestAudio.feed(state.call, TestAudio.silence(300))

    for source <- ~w(detector stt llm tts call) do
      assert_receive {:voice, {:log, %{source: ^source}}}, 2_000
    end
  end

  # LAB-19, LAB-1: the trace is its own call's, and its call runs the page's
  # stages and no others — a page that runs no model is sent no entry of one.
  test "a page that runs no stage is sent no entry of it (LAB-19)" do
    {_reply, state} = start(connect("stt"))
    on_exit(fn -> Call.close(state.call) end)

    TestAudio.feed(state.call, TestAudio.tone(200))
    TestAudio.feed(state.call, TestAudio.silence(300))

    assert_receive {:voice, {:log, %{source: "stt"}}}, 2_000
    refute_receive {:voice, {:log, %{source: "llm"}}}, 200
    refute_receive {:voice, {:log, %{source: "tts"}}}, 200
  end

  # LAB-20, LOG-8, LOG-9: an entry is one of the call's log lines — the time it
  # happened at, the source it came from, its kind — and the figures its event is
  # about are the numbers they are, as the page is sent them (XPORT-4).
  test "an entry carries its time, its source and its figures (LAB-20)" do
    {_reply, state} = start(connect("trace"))
    on_exit(fn -> Call.close(state.call) end)

    TestAudio.feed(state.call, TestAudio.tone(200))

    assert_receive {:voice, {:log, %{at: at, source: "detector", kind: "speech"} = line}}, 2_000
    assert is_integer(at) and at >= 0
    assert line.text =~ "start"
    assert %{"event" => "start", "level" => level} = line.figures
    assert is_float(level)

    assert {:push, {:text, reply}, _state} = LabSocket.handle_info({:voice, {:log, line}}, state)

    assert %{
             "type" => "log",
             "at" => ^at,
             "source" => "detector",
             "kind" => "speech",
             "text" => text,
             "figures" => %{"event" => "start", "level" => ^level}
           } = Jason.decode!(reply)

    assert text == line.text
  end

  # LAB-25: a level sample reaches the page as a JSON control message carrying
  # its time, its level and the frames it covers — and never as a binary frame,
  # which is the reply's audio and only a page that runs synthesis is written it
  # (LAB-4).
  test "a level sample is a control message and not an audio frame (LAB-25)" do
    state = connect("trace")
    sample = %{at: 100, level: 0.081, frames: 5}

    assert {:push, {:text, reply}, ^state} =
             LabSocket.handle_info({:voice, {:levels, %{samples: [sample]}}}, state)

    assert %{
             "type" => "levels",
             "samples" => [%{"at" => 100, "level" => 0.081, "frames" => 5}]
           } = Jason.decode!(reply)
  end

  # XPORT-1: the socket owns nothing that outlives it.
  test "closing the socket closes its call (XPORT-1)" do
    {_reply, state} = start(connect("llm"))
    id = state.call

    assert :ok = LabSocket.terminate(:normal, state)
    assert gone(id, 50)
  end

  # The configuration a choice must leave alone (LAB-9).
  defp config do
    for key <- [:lab, :stt, :llm, :tts], do: Application.get_env(:voice_assistant, key)
  end

  defp connect(page) do
    {:ok, state} = LabSocket.connect(%{params: %{"page" => page}})
    state
  end

  defp start(state, choices \\ %{}) do
    message = Jason.encode!(%{type: "start", choices: choices})

    assert {:push, {:text, reply}, state} =
             LabSocket.handle_in({message, [opcode: :text]}, state)

    {Jason.decode!(reply), state}
  end

  defp gone(_id, 0), do: false

  defp gone(id, tries) do
    if Call.state(id) == nil do
      true
    else
      Process.sleep(10)
      gone(id, tries - 1)
    end
  end
end
