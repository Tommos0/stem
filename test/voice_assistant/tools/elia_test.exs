defmodule VoiceAssistant.Tools.EliaTest do
  # The tool that reaches Elia (ELIA-1 to ELIA-5, ELIA-8, ELIA-10, ELIA-11):
  # what it needs granted, what the model is offered, what it posts and what it
  # answers, and what it says when Elia refuses. Elia is an in-process `Plug` in
  # every one of these, so no test reaches the network (HARNESS).
  #
  # TOOL-8's truncation is the turn's and not this tool's (ELIA-9): its coverage
  # for a tool is in `test/voice_assistant/tools_test.exs`. The tool is
  # asynchronous (ASYNC-1), so its deadline is the call's task deadline
  # (ASYNC-14, TOOL-9), covered in `test/voice_assistant/async_test.exs`.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Tools
  alias VoiceAssistant.Tools.Elia

  @url "http://elia.test/api/elia"
  @token "a-token"

  # ELIA-11: a tool's settings are what a call runs it with, so a test hands it a
  # `Plug` in Elia's place and the address and token it would have been given.
  defp settings(extra \\ []) do
    Tools.settings([granted: ["elia:operate"], elia_url: @url, elia_token: @token] ++ extra)
  end

  # Elia answering a status and a body, as its route does.
  defp answering(status, body) do
    fn conn ->
      {:ok, _body, conn} = Plug.Conn.read_body(conn)
      Plug.Conn.send_resp(conn, status, body)
    end
  end

  test "it needs elia:operate granted, and is offered only when it is (ELIA-1)" do
    assert Elia.capability() == "elia:operate"

    # A grant that covers nothing offers nothing, and one that covers the clock
    # and not Elia offers the clock alone: the offer is the grant and no more.
    assert Tools.offered(Tools.settings(granted: [])) == []

    assert Tools.offered(Tools.settings(granted: ["clock:read"]))
           |> Enum.map(& &1["function"]["name"]) == ["get_time"]

    assert Tools.offered(settings()) |> Enum.map(& &1["function"]["name"]) == ["ask_elia"]
  end

  test "its schema takes one string argument (ELIA-2)" do
    schema = Elia.schema()
    parameters = schema["function"]["parameters"]

    assert schema["function"]["name"] == "ask_elia"
    assert schema["type"] == "function"
    assert parameters["required"] == ["text"]
    assert parameters["additionalProperties"] == false
    assert map_size(parameters["properties"]) == 1
    assert parameters["properties"]["text"]["type"] == "string"
  end

  test "the text is one plain-text request, and Elia's reply is the result (ELIA-3, ELIA-5, ELIA-10)" do
    test = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn, body})
      Plug.Conn.send_resp(conn, 200, "Elia's answer")
    end

    assert {:ok, "Elia's answer"} = Elia.run(%{"text" => "start a chat"}, settings(plug: plug))

    # One request, carrying the configured address and token, and its body is the
    # text — and what comes back is Elia's reply, whole and alone (ELIA-10).
    assert_receive {:request, conn, "start a chat"}
    assert conn.method == "POST"
    assert conn.request_path == "/api/elia"
    assert Plug.Conn.get_req_header(conn, "x-elia-token") == [@token]
    assert Plug.Conn.get_req_header(conn, "content-type") == ["text/plain"]
  end

  test "a text that is missing or blank is refused, and no request is made (ELIA-8)" do
    test = self()

    plug = fn conn ->
      send(test, :hit)
      Plug.Conn.send_resp(conn, 200, "Elia's answer")
    end

    assert {:error, :no_text} = Elia.run(%{}, settings(plug: plug))
    assert {:error, :no_text} = Elia.run(%{"text" => "   "}, settings(plug: plug))
    refute_receive :hit, 100
  end

  test "a call that was not offered it does not find it by name (ELIA-4)" do
    grant = Tools.granted(Tools.settings(granted: ["clock:read"]))

    assert Tools.find(grant, "ask_elia") == :error
    assert {:ok, _tool} = Tools.find(grant, "get_time")
  end

  test "what Elia refuses is answered distinctly (ELIA-8)" do
    # Each is a different thing to say out loud, so each is a different answer.
    assert {:error, :token_refused} =
             Elia.run(%{"text" => "hi"}, settings(plug: answering(401, "")))

    assert {:error, :still_working} =
             Elia.run(%{"text" => "hi"}, settings(plug: answering(409, "")))

    assert {:error, :nothing_to_say} =
             Elia.run(%{"text" => "hi"}, settings(plug: answering(422, "")))

    assert {:error, {:elia, 500}} =
             Elia.run(%{"text" => "hi"}, settings(plug: answering(500, "boom")))
  end

  test "Elia that cannot be reached is answered as unreachable (ELIA-8)" do
    # Nothing listens on this port, which is the shape of Elia being down rather
    # than refusing: no server is asked, and no request leaves the machine.
    unreachable = settings(elia_url: "http://127.0.0.1:1/api/elia", plug: nil)

    assert {:error, {:unreachable, _reason}} = Elia.run(%{"text" => "hi"}, unreachable)
  end

  test "a request that failed is one request, and is not retried (ELIA-3)" do
    # Elia's own turn carries on whether or not this side hears about it, so a
    # second request would only spend the deadline twice.
    test = self()

    plug = fn conn ->
      send(test, :hit)
      Plug.Conn.send_resp(conn, 500, "boom")
    end

    assert {:error, {:elia, 500}} = Elia.run(%{"text" => "hi"}, settings(plug: plug))
    assert_receive :hit
    refute_receive :hit, 200
  end

  test "it is asynchronous: its call does not wait inside the turn (ASYNC-1)" do
    assert Elia.async?()
    assert [%{async?: true}] = Tools.granted(settings(tools: [Elia]))
  end
end
