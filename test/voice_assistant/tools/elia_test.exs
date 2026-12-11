defmodule VoiceAssistant.Tools.EliaTest do
  # The two tools that reach Elia (ELIA-1 to ELIA-16): what they need granted,
  # what the model is offered, what they post, which chat they read and what
  # they answer, and what they say when Elia refuses. Elia is an in-process
  # `Plug` in every one of these — both the post and the read of a chat — so no
  # test reaches the network (ELIA-11, HARNESS).
  #
  # TOOL-8's truncation is the turn's and not these tools' (ELIA-9): its coverage
  # for a tool is in `test/voice_assistant/tools_test.exs`. They are
  # asynchronous (ASYNC-1), so their deadline is the call's task deadline
  # (ASYNC-14, TOOL-9), covered in `test/voice_assistant/async_test.exs`.
  use ExUnit.Case, async: true

  alias VoiceAssistant.Session
  alias VoiceAssistant.Tools
  alias VoiceAssistant.Tools.Elia
  alias VoiceAssistant.Tools.Elia.Ask
  alias VoiceAssistant.Tools.Elia.Topic
  alias VoiceAssistant.Tools.Elia.Unwatch

  @url "http://elia.test/api/elia"
  @token "a-token"

  # ELIA-11: a tool's settings are what a call runs it with, so a test hands it a
  # `Plug` in Elia's place, the address and token it would have been given, and
  # the session whose topic it keeps (ELIA-13).
  defp settings(session, extra \\ []) do
    Tools.settings(
      [
        granted: ["elia:operate"],
        elia_url: @url,
        elia_token: @token,
        elia_poll_ms: 1,
        session: session
      ] ++ extra
    )
  end

  ## Elia, in process (EAPI-1, EAPI-26)

  # A post is accepted with the id of the chat it went to — the one `chat_id`
  # names, or a new one — and a chat's messages are answered from what the test
  # scripted for its reads, the last snapshot as often as the tool asks.
  defp elia(test, chats) do
    {:ok, store} = Agent.start_link(fn -> %{chats: chats, reads: %{}, said: %{}} end)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.method, conn.path_info} do
        {"POST", ["api", "elia"]} ->
          accept(conn, store, test, body)

        {"GET", ["api", "elia", "chats", id, "messages"]} ->
          chat(conn, store, test, id)

        _route ->
          Plug.Conn.send_resp(conn, 404, ~s({"error":"no such route"}))
      end
    end

    {store, plug}
  end

  defp accept(conn, store, test, body) do
    chat =
      Agent.get_and_update(store, fn state ->
        chat = conn.query_params["chat_id"] || "chat-#{map_size(state.said) + 1}"
        {chat, %{state | said: Map.update(state.said, chat, [body], &(&1 ++ [body]))}}
      end)

    send(test, {:post, conn, body, conn.query_params})

    Plug.Conn.send_resp(conn, 202, Jason.encode!(%{chat_id: chat}))
  end

  defp chat(conn, store, test, id) do
    case Agent.get_and_update(store, &read(&1, id)) do
      {:ok, status, messages} ->
        send(test, {:read, id})

        Plug.Conn.send_resp(
          conn,
          200,
          Jason.encode!(%{chat_id: id, status: status, messages: messages})
        )

      :none ->
        Plug.Conn.send_resp(conn, 404, ~s({"error":"No such chat."}))
    end
  end

  defp read(state, id) do
    case {Map.fetch(state.chats, id), Map.fetch(state.said, id)} do
      {:error, :error} ->
        {:none, state}

      {scripted, said} ->
        snapshots = elem_or(scripted, [%{"status" => "idle", "messages" => []}])
        read = Map.get(state.reads, id, 0)
        snapshot = Enum.at(snapshots, read) || List.last(snapshots)
        said = elem_or(said, [])

        messages = Enum.map(said, &user_message/1) ++ snapshot["messages"]

        {{:ok, snapshot["status"], messages},
         %{state | reads: Map.put(state.reads, id, read + 1)}}
    end
  end

  defp elem_or({:ok, value}, _default), do: value
  defp elem_or(:error, default), do: default

  defp user_message(text),
    do: %{"role" => "user", "content" => [%{"type" => "text", "text" => text}]}

  defp assistant(text) do
    %{"role" => "assistant", "content" => [%{"type" => "text", "text" => text}]}
  end

  # Elia answering one status and one body, as its routes do.
  defp answering(status, body) do
    fn conn ->
      {:ok, _body, conn} = Plug.Conn.read_body(conn)
      Plug.Conn.send_resp(conn, status, body)
    end
  end

  defp posts(test, acc \\ []) do
    receive do
      {:post, conn, body, query} -> posts(test, [{conn, body, query} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp reads(test, acc \\ []) do
    receive do
      {:read, id} -> reads(test, [id | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  ## What the model is offered (ELIA-1, ELIA-2, ELIA-4, ELIA-15)

  test "both tools need elia:operate granted, and are offered only when it is (ELIA-1, ELIA-15)" do
    assert Ask.capability() == "elia:operate"
    assert Topic.capability() == "elia:operate"

    # A grant that covers nothing offers nothing, and one that covers the clock
    # and not Elia offers the clock alone: the offer is the grant and no more.
    assert Tools.offered(Tools.settings(granted: [])) == []

    assert Tools.offered(Tools.settings(granted: ["clock:read"]))
           |> Enum.map(& &1["function"]["name"]) == ["get_time"]

    # MON-17: the watch's own tool is offered under the same grant, because
    # what it stops is that session's watch and nothing else.
    assert Unwatch.capability() == "elia:operate"

    assert Tools.offered(settings(nil)) |> Enum.map(& &1["function"]["name"]) ==
             ["ask_elia", "start_elia_topic", "stop_watching_elia"]
  end

  test "each schema takes one string argument (ELIA-2, ELIA-15)" do
    for {module, name} <- [{Ask, "ask_elia"}, {Topic, "start_elia_topic"}] do
      schema = module.schema()
      parameters = schema["function"]["parameters"]

      assert schema["type"] == "function"
      assert schema["function"]["name"] == name
      assert parameters["required"] == ["text"]
      assert parameters["additionalProperties"] == false
      assert map_size(parameters["properties"]) == 1
      assert parameters["properties"]["text"]["type"] == "string"
    end
  end

  test "a call that was not offered them does not find them by name (ELIA-4)" do
    grant = Tools.granted(Tools.settings(granted: ["clock:read"]))

    assert Tools.find(grant, "ask_elia") == :error
    assert Tools.find(grant, "start_elia_topic") == :error
    assert {:ok, _tool} = Tools.find(grant, "get_time")
  end

  ## The post and the read (ELIA-3, ELIA-5, ELIA-10)

  test "the text is posted plain, and the chat it names is read for the result (ELIA-3, ELIA-5)" do
    session = Session.begin()
    {_store, plug} = elia(self(), %{"chat-1" => [said("Elia's answer")]})

    assert {:ok, "Elia's answer"} =
             Ask.run(%{"text" => "start a chat"}, settings(session, plug: plug))

    # One post, carrying the configured address and token, and its body is the
    # text — with no chat named, since the session has no topic yet (ELIA-12).
    assert [{conn, "start a chat", query}] = posts(self())
    assert conn.method == "POST"
    assert conn.request_path == "/api/elia"
    assert Plug.Conn.get_req_header(conn, "x-elia-token") == [@token]
    assert Plug.Conn.get_req_header(conn, "content-type") == ["text/plain"]
    assert query == %{}

    # And the read is of the chat the answer named, which is the topic from then
    # on (ELIA-13). The second read is the watch that starts on the topic once
    # the ask has answered (MON-1, MON-5): the reply is what it has already been
    # told, not news.
    assert reads(self()) == ["chat-1", "chat-1"]
    assert Session.topic(session) == "chat-1"
  end

  test "the reply is the operator's words, and not its reasoning or its calls (ELIA-10)" do
    session = Session.begin()

    script = %{
      "chat-1" => [
        %{
          "status" => "idle",
          "messages" => [
            %{
              "role" => "assistant",
              "content" => [
                %{"type" => "reasoning", "text" => "let me think about this"},
                %{"type" => "tool_call", "name" => "chat_start", "arguments" => "{}"}
              ]
            },
            %{
              "role" => "tool",
              "content" => [%{"type" => "tool_result", "text" => "the chat began"}]
            },
            %{
              "role" => "assistant",
              "content" => [
                %{"type" => "text", "text" => "We're on it."},
                %{"type" => "text", "text" => "The chat is 1234."}
              ]
            }
          ]
        }
      ]
    }

    {_store, plug} = elia(self(), script)

    assert {:ok, "We're on it.\nThe chat is 1234."} =
             Ask.run(%{"text" => "start it"}, settings(session, plug: plug))
  end

  test "a post that failed is one post, and is not retried (ELIA-3)" do
    # Elia's own turn carries on whether or not this side hears about it, so a
    # second post would only spend the deadline twice.
    test = self()

    plug = fn conn ->
      send(test, :hit)
      Plug.Conn.send_resp(conn, 500, "boom")
    end

    assert {:error, {:elia, 500}} =
             Ask.run(%{"text" => "hi"}, settings(Session.begin(), plug: plug))

    assert_receive :hit
    refute_receive :hit, 100
  end

  ## The topic (ELIA-12, ELIA-13, ELIA-16)

  test "an ask continues the session's topic, and a later call asks the same chat (ELIA-12, ELIA-13)" do
    session = Session.begin()
    {_store, plug} = elia(self(), %{"chat-1" => [said("ok")]})

    assert {:ok, "ok"} = Ask.run(%{"text" => "start a chat"}, settings(session, plug: plug))
    assert Session.topic(session) == "chat-1"

    # The next ask of that call, and the first of a later one in the same
    # session, both name the chat the first ask started: asking again is the
    # same operator being asked.
    assert {:ok, "ok"} = Ask.run(%{"text" => "how is it going?"}, settings(session, plug: plug))

    # A later call of the same session — its settings built again, as a call
    # builds them when it starts — asks the chat the earlier one asked.
    assert {:ok, "ok"} = Ask.run(%{"text" => "and now?"}, settings(session, plug: plug))

    assert Enum.map(posts(self()), fn {_conn, body, query} -> {body, query} end) == [
             {"start a chat", %{}},
             {"how is it going?", %{"chat_id" => "chat-1"}},
             {"and now?", %{"chat_id" => "chat-1"}}
           ]
  end

  test "a session's topic is a chat id, and a file holding anything else is no topic (ELIA-13)" do
    session = Session.begin()

    assert Session.topic(session) == nil

    # A file a crash left half written, or one an older version wrote, is read as
    # no topic rather than joined into a URL: the next ask starts a chat.
    File.write!(Session.topic_path(session), "not a chat id/../etc")
    assert Session.topic(session) == nil

    assert :ok = Session.put_topic(session, "2f1c5a9e-6d3b-4a1e-9a55-3f2b7c0d1e44")
    assert Session.topic(session) == "2f1c5a9e-6d3b-4a1e-9a55-3f2b7c0d1e44"

    # A call that belongs to no session keeps nothing, and is not an error.
    assert :ok = Session.put_topic(nil, "a-chat")
    assert Session.topic(nil) == nil
  end

  test "a new topic is posted with no chat named, and is the topic from then on (ELIA-16)" do
    session = Session.begin()
    {_store, plug} = elia(self(), %{"chat-1" => [said("ok")], "chat-2" => [said("ok")]})

    assert {:ok, "ok"} = Ask.run(%{"text" => "start a chat"}, settings(session, plug: plug))
    assert Session.topic(session) == "chat-1"

    # The caller turned to something else: a new chat, with no thread from the
    # first one, and it is the topic afterwards.
    assert {:ok, "ok"} =
             Topic.run(%{"text" => "something else entirely"}, settings(session, plug: plug))

    assert Session.topic(session) == "chat-2"

    assert {:ok, "ok"} = Ask.run(%{"text" => "how is that going?"}, settings(session, plug: plug))

    # Nothing was said to the chat that was the topic, and nothing about it was
    # asked: a topic that is left is left as it is.
    assert Enum.map(posts(self()), fn {_conn, body, query} -> {body, query} end) == [
             {"start a chat", %{}},
             {"something else entirely", %{}},
             {"how is that going?", %{"chat_id" => "chat-2"}}
           ]
  end

  ## The reply, and the wait for it (ELIA-14)

  test "a message a running turn is still writing is not the reply (ELIA-14)" do
    session = Session.begin()

    writing = %{
      "status" => "working",
      "messages" => [Map.put(assistant("half a sentence"), "streaming", true)]
    }

    done = said("half a sentence, and the rest")
    {_store, plug} = elia(self(), %{"chat-1" => [writing, done]})

    assert {:ok, "half a sentence, and the rest"} =
             Ask.run(%{"text" => "go"}, settings(session, plug: plug))

    # Two reads: the running turn's message, and then the reply once its turn
    # was over — and one more for the watch the answer starts (MON-1, MON-5).
    assert reads(self()) == ["chat-1", "chat-1", "chat-1"]
  end

  test "a turn that ends without a word is answered as no reply (ELIA-14)" do
    session = Session.begin()

    silent = %{
      "status" => "idle",
      "messages" => [
        %{"role" => "tool", "content" => [%{"type" => "tool_result", "text" => "started"}]}
      ]
    }

    {_store, plug} = elia(self(), %{"chat-1" => [silent]})

    assert {:ok, reply} = Ask.run(%{"text" => "go"}, settings(session, plug: plug))
    assert reply == Elia.no_reply()
  end

  test "a chat that has not answered by the task deadline is a timeout (ELIA-14)" do
    session = Session.begin()

    writing = %{"status" => "working", "messages" => [assistant("still going")]}
    {_store, plug} = elia(self(), %{"chat-1" => [writing]})

    assert {:error, :elia_timeout} =
             Ask.run(%{"text" => "go"}, settings(session, plug: plug, task_timeout_ms: 40))

    # It read while the turn ran, and stopped at the deadline instead of waiting
    # for good.
    assert reads(self()) != []
  end

  ## What Elia refuses (ELIA-8)

  test "a text that is missing or blank is refused, and no request is made (ELIA-8)" do
    test = self()

    plug = fn conn ->
      send(test, :hit)
      Plug.Conn.send_resp(conn, 202, ~s({"chat_id":"chat-1"}))
    end

    settings = settings(Session.begin(), plug: plug)

    assert {:error, :no_text} = Ask.run(%{}, settings)
    assert {:error, :no_text} = Ask.run(%{"text" => "   "}, settings)
    assert {:error, :no_text} = Topic.run(%{"text" => ""}, settings)
    refute_receive :hit, 100
  end

  test "what Elia refuses is answered distinctly (ELIA-8)" do
    # Each is a different thing to say out loud, so each is a different answer.
    session = Session.begin()

    for {status, error} <- [
          {401, :token_refused},
          {404, :no_such_chat},
          {409, :text_not_taken},
          {422, :nothing_to_say},
          {429, :queue_full},
          {503, :chat_unavailable}
        ] do
      assert {:error, ^error} =
               Ask.run(%{"text" => "hi"}, settings(session, plug: answering(status, "{}")))
    end

    assert {:error, {:elia, 500}} =
             Ask.run(%{"text" => "hi"}, settings(session, plug: answering(500, "boom")))

    # A 202 that names no chat is not an answer to a post either (ELIA-3).
    assert {:error, {:elia, :no_chat_id}} =
             Ask.run(%{"text" => "hi"}, settings(session, plug: answering(202, "{}")))
  end

  test "Elia that cannot be reached is answered as unreachable (ELIA-8)" do
    # Nothing listens on this port, which is the shape of Elia being down rather
    # than refusing: no server is asked, and no request leaves the machine.
    unreachable = settings(Session.begin(), elia_url: "http://127.0.0.1:1/api/elia", plug: nil)

    assert {:error, {:unreachable, _reason}} = Ask.run(%{"text" => "hi"}, unreachable)
  end

  test "both are asynchronous: their calls do not wait inside the turn (ASYNC-1)" do
    assert Ask.async?()
    assert Topic.async?()

    assert [%{async?: true}, %{async?: true}] =
             Tools.granted(settings(nil, tools: [Ask, Topic]))
  end

  defp said(text), do: %{"status" => "idle", "messages" => [assistant(text)]}
end
