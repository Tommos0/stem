defmodule VoiceAssistantWeb.CallSocketTest do
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.Call
  alias VoiceAssistantWeb.{CallSocket, Endpoint}

  defp start_message(id), do: Jason.encode!(%{type: "start", call_id: id})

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
