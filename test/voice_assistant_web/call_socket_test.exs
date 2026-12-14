defmodule VoiceAssistantWeb.CallSocketTest do
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Session}
  alias VoiceAssistantWeb.{CallSocket, Endpoint}

  defp start_message(id, session_id \\ nil) do
    Jason.encode!(%{type: "start", call_id: id, session_id: session_id})
  end

  defp typed_message(text), do: Jason.encode!(%{type: "text", text: text})

  # A call the tests own, with the fakes for its stages, registered under the id
  # the socket is about to start: the socket finds it running and uses it, so
  # what a frame does is this call's doing and no vendor is opened for it
  # (HARNESS-5).
  defp running_call(session) do
    id = "socket-#{System.unique_integer([:positive])}"

    {:ok, _pid} =
      Call.start(id, self(),
        session: session,
        stt: FakeSTT.defaults(),
        llm: FakeLLM.defaults(),
        tts: FakeTTS.defaults()
      )

    on_exit(fn -> Call.close(id) end)
    id
  end

  # A cast is answered after it returns, so a test waits for what the call wrote
  # rather than for the cast itself.
  defp wait_until(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(10) && wait_until(fun, tries - 1)
    end
  end

  # The socket is mounted with `Phoenix.Endpoint.socket/3`, so the transport
  # runs `connect/1` before any WebSock callback: a module that implements only
  # `WebSock` raises there and every browser connection is a 500 (XPORT-1).
  test "the mounted socket answers the transport, at the path the client dials (XPORT-1)" do
    assert {"/call", CallSocket, opts} =
             Enum.find(Endpoint.__sockets__(), &match?({"/call", CallSocket, _}, &1))

    # Phoenix appends the transport's own path unless it is given one; the
    # endpoint passes `path: "/"` so that this is exactly `/call`.
    assert opts |> Keyword.fetch!(:websocket) |> Keyword.get(:path) == "/"

    # Dispatch reaches the socket and the transport answers 400 for a request
    # that is not a WebSocket handshake, instead of falling through to the
    # router (which is what a missing `connect/1` looks like from outside).
    assert %Plug.Conn{halted: true, status: 400} =
             Endpoint.socket_dispatch(build_conn(:get, "/call"), [])
  end

  test "a path that is not a socket's falls through to the router" do
    assert %Plug.Conn{halted: false} = Endpoint.socket_dispatch(build_conn(:get, "/nowhere"), [])
  end

  test "a start message starts a call and answers with its id (XPORT-1)" do
    id = "socket-#{System.unique_integer([:positive])}"
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, state} =
             CallSocket.handle_in({start_message(id), [opcode: :text]}, state)

    assert %{"type" => "started", "call_id" => ^id} = Jason.decode!(reply)
    assert state.call == id
    on_exit(fn -> Call.close(id) end)
  end

  # XPORT-4, SESS-10: the start names the session the call continues, and the
  # answer names it back.
  test "a start continues the session it names (XPORT-4, SESS-10)" do
    id = "socket-#{System.unique_integer([:positive])}"
    session = Session.begin()
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, state} =
             CallSocket.handle_in({start_message(id, session), [opcode: :text]}, state)

    assert state.call == id

    assert %{"type" => "started", "call_id" => ^id, "session_id" => ^session} =
             Jason.decode!(reply)

    assert Call.session(id) == session
    on_exit(fn -> Call.close(id) end)
  end

  # XPORT-4, SESS-11: a start that names no session begins one, and the page is
  # told which.
  test "a start that names no session begins one (XPORT-4, SESS-11)" do
    id = "socket-#{System.unique_integer([:positive])}"
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, _state} =
             CallSocket.handle_in({start_message(id), [opcode: :text]}, state)

    assert %{"type" => "started", "call_id" => ^id, "session_id" => session} =
             Jason.decode!(reply)

    assert Session.exists?(session)
    on_exit(fn -> Call.close(id) end)
  end

  # XPORT-4, SESS-8: a call asked to continue a session that is not there is
  # refused with a reason, rather than quietly beginning another conversation.
  test "a start that continues a session that is not there is refused (XPORT-4, SESS-8)" do
    id = "socket-#{System.unique_integer([:positive])}"
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_in({start_message(id, "no-such-session"), [opcode: :text]}, state)

    assert %{"type" => "error", "error" => error} = Jason.decode!(reply)
    assert error =~ "no such session"
    assert Call.state(id) == nil
  end

  test "audio before a start is refused, and the socket stays open (XPORT-8)" do
    {:ok, state} = CallSocket.init(%{})
    frame = <<0::signed-little-16>>

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_in({frame, [opcode: :binary]}, state)

    assert %{"type" => "error"} = Jason.decode!(reply)
  end

  test "a hypothesis goes back as a control frame (XPORT-4)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_info({:voice, {:partial, %{transcript: "half a sen"}}}, state)

    assert %{"type" => "partial", "transcript" => "half a sen"} = Jason.decode!(reply)
  end

  # XPORT-4, LOG-7: the assistant's reply reaches the page as a control message
  # of its own, a delta at a time, for the conversation pane.
  test "a reply delta goes back as a control frame (XPORT-4)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_info({:voice, {:reply, %{text: "Hello the"}}}, state)

    assert %{"type" => "reply", "text" => "Hello the"} = Jason.decode!(reply)
  end

  # XPORT-19, VIEW-2: the model's reasoning goes to the page as a control message
  # of its own — the turn's reasoning block — and never as the reply's text.
  test "a piece of the model's reasoning goes back as a control frame (XPORT-19)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, thought}, ^state} =
             CallSocket.handle_info({:voice, {:reasoning, %{text: "the tower is 330 m"}}}, state)

    assert %{"type" => "reasoning", "text" => "the tower is 330 m"} = Jason.decode!(thought)
  end

  # XPORT-4, VIEW-16: a request to the model goes back as a control frame of its
  # own — every message it carried, in the order it carried them, with what
  # answered it — and never as a log line, which is one line (LOG-2).
  test "a request goes back as a control frame (XPORT-4, VIEW-16)" do
    {:ok, state} = CallSocket.init(%{})

    request = %{
      at: 1_200,
      source: "llm",
      text: "request, 2 messages",
      messages: [
        %{"role" => "system", "content" => "You are a voice assistant."},
        %{"role" => "user", "content" => "What time is it?"}
      ],
      figures: %{
        "provider" => "VoiceAssistant.Chat.LLM.Groq",
        "model" => "llama-3.1-8b",
        "tools" => []
      }
    }

    assert {:push, {:text, frame}, ^state} =
             CallSocket.handle_info({:voice, {:request, request}}, state)

    assert %{
             "type" => "request",
             "at" => 1_200,
             "source" => "llm",
             "text" => "request, 2 messages",
             "messages" => [
               %{"role" => "system", "content" => "You are a voice assistant."},
               %{"role" => "user", "content" => "What time is it?"}
             ],
             "figures" => %{"model" => "llama-3.1-8b"}
           } = Jason.decode!(frame)
  end

  # XPORT-4: a tool call the model asked for goes back as a control frame of its
  # own, for the page and for the tool loop that answers it.
  test "a tool call goes back as a control frame (XPORT-4)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, tool}, ^state} =
             CallSocket.handle_info(
               {:voice, {:tool, %{name: "get_time", arguments: "{}"}}},
               state
             )

    assert %{"type" => "tool", "name" => "get_time", "arguments" => "{}"} = Jason.decode!(tool)
  end

  # LOG-2, LOG-4, LOG-8, LOG-9: a log line is a control frame of its own,
  # carrying its time, its source, its kind, its text and its figures.
  test "a log line goes back as a control frame (LOG-2, LOG-4, LOG-8, LOG-9)" do
    {:ok, state} = CallSocket.init(%{})

    line = %{
      at: 42,
      source: "detector",
      kind: "speech",
      text: "start, level 0.070",
      figures: %{event: "start", level: 0.07}
    }

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_info({:voice, {:log, line}}, state)

    assert %{
             "type" => "log",
             "at" => 42,
             "source" => "detector",
             "kind" => "speech",
             "text" => "start, level 0.070",
             "figures" => %{"event" => "start", "level" => 0.07}
           } = Jason.decode!(reply)
  end

  # LAB-25: the level of the inbound audio reaches the page as a control message
  # of its own — a JSON text frame, never an audio frame, which only a page that
  # runs synthesis is written (LAB-4).
  test "a level sample goes back as a control frame (LAB-25)" do
    {:ok, state} = CallSocket.init(%{})
    sample = %{at: 100, level: 0.194, frames: 5}

    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_info({:voice, {:levels, %{samples: [sample]}}}, state)

    assert %{
             "type" => "levels",
             "samples" => [%{"at" => 100, "level" => 0.194, "frames" => 5}]
           } = Jason.decode!(reply)
  end

  # XPORT-16: a `text` frame is the call's turn — the session's transcript has
  # it as a typed final, with no speech behind it — and the socket stays open
  # for the next frame.
  test "a typed message is the call's turn (XPORT-16)" do
    session = Session.begin()
    id = running_call(session)
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, started}, state} =
             CallSocket.handle_in({start_message(id), [opcode: :text]}, state)

    assert %{"type" => "started", "call_id" => ^id} = Jason.decode!(started)

    assert {:ok, ^state} =
             CallSocket.handle_in({typed_message("typed, not spoken"), [opcode: :text]}, state)

    assert wait_until(fn -> Enum.any?(Session.read(session), &(&1["kind"] == "final")) end)

    line = Enum.find(Session.read(session), &(&1["kind"] == "final"))
    assert line["transcript"] == "typed, not spoken"
    assert line["input"] == "typed"
  end

  # XPORT-16, XPORT-8: a frame with nothing to say, and one sent before a call
  # has started, is refused with a message the page can show — the socket stays
  # open either way, so the page can try again.
  test "a text frame with nothing to say, and one before a call, are refused (XPORT-16)" do
    {:ok, state} = CallSocket.init(%{})

    # No call is running, so there is no turn to put a message in.
    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_in({typed_message("hello"), [opcode: :text]}, state)

    assert %{"type" => "error", "error" => "no_call"} = Jason.decode!(reply)

    # A frame with no text at all is not a message.
    assert {:push, {:text, reply}, ^state} =
             CallSocket.handle_in({Jason.encode!(%{type: "text"}), [opcode: :text]}, state)

    assert %{"type" => "error", "error" => "bad_message"} = Jason.decode!(reply)

    # Nor is one that is only spaces, and the call is not given it.
    session = Session.begin()
    id = running_call(session)

    assert {:push, {:text, _started}, state} =
             CallSocket.handle_in({start_message(id), [opcode: :text]}, state)

    assert {:push, {:text, reply}, state} =
             CallSocket.handle_in({typed_message("   "), [opcode: :text]}, state)

    assert %{"type" => "error", "error" => "bad_message"} = Jason.decode!(reply)
    refute Enum.any?(Session.read(session), &(&1["kind"] == "final"))

    # The socket is still a socket: the next frame is a turn like any other.
    assert {:ok, ^state} =
             CallSocket.handle_in({typed_message("now this one"), [opcode: :text]}, state)

    assert wait_until(fn -> Enum.any?(Session.read(session), &(&1["kind"] == "final")) end)
  end

  # XPORT-18: a call that ends of itself takes its socket with it, after the page
  # has been told why — so no page is left holding a socket whose call is gone.
  test "a call that ends of itself closes its socket (XPORT-18)" do
    id = running_call(Session.begin())
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, _started}, state} =
             CallSocket.handle_in({start_message(id), [opcode: :text]}, state)

    assert {:push, {:text, reply}, state} =
             CallSocket.handle_info({:voice, {:call_end, :idle_timeout}}, state)

    assert %{"type" => "call_end", "reason" => "idle_timeout"} = Jason.decode!(reply)

    # The call is gone, so nothing here closes it again, and the socket stops.
    assert state.call == nil
    assert {:stop, :normal, _state} = CallSocket.handle_info(:close_after_call_end, state)
  end

  test "a message that is not JSON is refused (XPORT-8)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, _}, ^state} =
             CallSocket.handle_in({"not json", [opcode: :text]}, state)
  end

  test "outbound audio goes back as a binary frame (XPORT-3)" do
    {:ok, state} = CallSocket.init(%{})
    frame = <<1::signed-little-16, 2::signed-little-16>>

    assert {:push, {:binary, ^frame}, %{call: nil}} =
             CallSocket.handle_info({:voice, {:audio, frame}}, state)
  end

  test "a state event goes back as JSON (XPORT-2, XPORT-4)" do
    {:ok, state} = CallSocket.init(%{})

    assert {:push, {:text, reply}, _} =
             CallSocket.handle_info({:voice, {:state, :listening}}, state)

    assert %{"type" => "state", "state" => "listening"} = Jason.decode!(reply)
  end
end
