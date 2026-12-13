defmodule VoiceAssistant.MonitorTest do
  # The watch a session keeps on the chat it asked (`specs/monitor.md`, MON).
  # Elia is an in-process `Plug` in every one of these — both the post an update
  # question makes and the read of a chat — so no test reaches the network or
  # needs a key (HARNESS).
  use ExUnit.Case, async: true

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Session, Watch}
  alias VoiceAssistant.Tools
  alias VoiceAssistant.Tools.Elia.Unwatch

  @url "http://elia.test/api/elia"
  @token "a-token"

  ## Elia, in process (EAPI-1, EAPI-26)

  # The chat a test watches: its status and its messages, oldest first, and the
  # texts an update question posted to it, which is what MON-6 is about.
  defp elia(status \\ "working") do
    {:ok, store} =
      Agent.start_link(fn ->
        %{chats: %{"chat-1" => %{"status" => status, "messages" => []}}, asked: [], posts: []}
      end)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.method, conn.path_info} do
        {"POST", ["api", "elia"]} ->
          post(conn, store, body)

        {"GET", ["api", "elia", "chats", id, "messages"]} ->
          read(conn, store, id)

        _route ->
          Plug.Conn.send_resp(conn, 404, ~s({"error":"no such route"}))
      end
    end

    {store, plug}
  end

  defp post(conn, store, text) do
    id = conn.query_params["chat_id"] || "chat-1"

    Agent.update(store, fn state ->
      chat = Map.get(state.chats, id, %{"status" => "working", "messages" => []})
      messages = chat["messages"] ++ [user(text)]

      %{
        state
        | chats: Map.put(state.chats, id, %{chat | "messages" => messages}),
          posts: state.posts ++ [text]
      }
    end)

    Plug.Conn.send_resp(conn, 202, Jason.encode!(%{chat_id: id}))
  end

  defp read(conn, store, id) do
    chat =
      Agent.get(store, fn state ->
        Map.get(state.chats, id)
      end)

    case chat do
      nil ->
        Plug.Conn.send_resp(conn, 404, ~s({"error":"No such chat."}))

      chat ->
        Plug.Conn.send_resp(
          conn,
          200,
          Jason.encode!(%{chat_id: id, status: chat["status"], messages: chat["messages"]})
        )
    end
  end

  defp user(text), do: %{"role" => "user", "content" => [%{"type" => "text", "text" => text}]}

  defp assistant(text),
    do: %{"role" => "assistant", "content" => [%{"type" => "text", "text" => text}]}

  defp say(store, id, text) do
    Agent.update(store, fn state ->
      chat = Map.fetch!(state.chats, id)

      %{
        state
        | chats:
            Map.put(state.chats, id, %{chat | "messages" => chat["messages"] ++ [assistant(text)]})
      }
    end)
  end

  defp status(store, id, status) do
    Agent.update(store, fn state ->
      chat = Map.fetch!(state.chats, id)
      %{state | chats: Map.put(state.chats, id, %{chat | "status" => status})}
    end)
  end

  defp posts(store), do: Agent.get(store, & &1.posts)

  ## the watch's own settings

  defp settings(session, store, extra \\ []) do
    base =
      [
        granted: ["elia:operate"],
        elia_url: @url,
        elia_token: @token,
        elia_poll_ms: 1,
        elia_monitor_ms: 20,
        elia_heartbeat_ms: 60_000,
        elia_update_wait_ms: 1_000,
        elia_monitor_failures: 3,
        elia_watch_max_ms: 60_000,
        session: session,
        plug: plug(store)
      ]

    base |> Tools.settings() |> Keyword.merge(extra)
  end

  defp plug(store) do
    # The plug a test built is a closure over its store; it is rebuilt here from
    # the store so that a setting can carry it (HARNESS-5).
    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.method, conn.path_info} do
        {"POST", ["api", "elia"]} -> post(conn, store, body)
        {"GET", ["api", "elia", "chats", id, "messages"]} -> read(conn, store, id)
        _route -> Plug.Conn.send_resp(conn, 404, ~s({"error":"no such route"}))
      end
    end
  end

  defp start_watch(session, chat, settings) do
    {:ok, pid} = Watch.start(session, chat, settings)
    on_exit(fn -> Watch.stop(session) end)
    pid
  end

  defp await(fun, tries \\ 100) do
    Enum.reduce_while(1..tries, nil, fn _n, _acc ->
      case fun.() do
        nil -> Process.sleep(10) && {:cont, nil}
        value -> {:halt, value}
      end
    end)
  end

  defp events(session), do: Session.kept_events(session)

  defp watch_lines(session),
    do: session |> Session.read() |> Enum.filter(&(&1["kind"] == "watch"))

  ## MON-1 to MON-9: what the watch reads, and what it makes an event

  test "a watch reads its chat and makes what the caller has not heard an event (MON-1, MON-3, MON-4, MON-9)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "I have read the file")

    # MON-5: what the chat holds when the watch starts is what the caller was
    # told, so it is not an event.
    _pid = start_watch(session, "chat-1", settings(session, store))
    Process.sleep(60)
    assert events(session) == []

    # MON-4: a message after it is news.
    say(store, "chat-1", "the test fails in the parser")

    assert [event] = await(fn -> if(events(session) == [], do: nil, else: events(session)) end)
    assert event["source"] == "news"
    assert event["text"] =~ "the test fails in the parser"

    # MON-9: the event is a final of the transcript, carrying `input: "event"`.
    assert [line] =
             session
             |> Session.read()
             |> Enum.filter(&(&1["kind"] == "final" and &1["input"] == "event"))

    assert line["source"] == "news"
    assert line["chat"] == "chat-1"
    assert line["transcript"] =~ "the test fails in the parser"

    # MON-2: the record says how much of the chat was presented.
    assert %{seen: 2, chat: "chat-1"} = Watch.record(session)
  end

  test "the reply an ask answered is not news (MON-5)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "done: I changed three files")

    _pid = start_watch(session, "chat-1", settings(session, store))
    Process.sleep(100)

    assert events(session) == []
    assert Session.read(session) |> Enum.filter(&(&1["kind"] == "final")) == []
  end

  test "a status that changes with nothing said is an event too (MON-4)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "still going")
    _pid = start_watch(session, "chat-1", settings(session, store))

    status(store, "chat-1", "idle")

    assert [event] = await(fn -> if(events(session) == [], do: nil, else: events(session)) end)
    assert event["text"] =~ "idle"
  end

  test "a chat that has said nothing is asked for an update, and its answer is the event (MON-6, MON-7)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "I started")

    # MON-6: the question is a text posted to the chat, as an ask posts one.
    _pid = start_watch(session, "chat-1", settings(session, store, elia_heartbeat_ms: 10))

    assert :ok = await(fn -> if(posts(store) == [], do: nil, else: :ok) end)
    assert [question] = posts(store)
    assert question =~ "stand van het werk"

    # MON-7: its answer is read and becomes the event, and the question itself
    # is not told to the caller as news.
    say(store, "chat-1", "twee van de drie tests slagen")

    assert [event] = await(fn -> if(events(session) == [], do: nil, else: events(session)) end)
    assert event["source"] in ["update", "news"]
    assert event["text"] =~ "twee van de drie tests slagen"
  end

  test "a failed read does not stop the watch, and enough of them do (MON-8)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "hi")

    _pid = start_watch(session, "chat-1", settings(session, store, elia_monitor_failures: 2))

    # Elia's side goes away: every read answers 404 now.
    Agent.update(store, fn state -> %{state | chats: Map.delete(state.chats, "chat-1")} end)

    assert :ok = await(fn -> if(Watch.watching?(session), do: nil, else: :ok) end)

    assert Enum.any?(
             watch_lines(session),
             &(&1["event"] == "stopped" and &1["reason"] =~ "failed")
           )
  end

  test "a session watches one chat, and a new topic replaces the watch (MON-1)" do
    {store, _plug} = elia()
    session = Session.begin()

    Agent.update(store, fn state ->
      %{state | chats: Map.put(state.chats, "chat-2", %{"status" => "working", "messages" => []})}
    end)

    _pid = start_watch(session, "chat-1", settings(session, store))
    assert %{chat: "chat-1"} = Watch.record(session)

    {:ok, pid} = Watch.start(session, "chat-2", settings(session, store))

    assert %{chat: "chat-2"} = Watch.record(session)
    assert Watch.record(session) |> Map.get(:chat) == "chat-2"
    assert Process.alive?(pid)
  end

  test "a watch stops itself at its deadline, saying so (MON-16)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "hi")

    _pid = start_watch(session, "chat-1", settings(session, store, elia_watch_max_ms: 10))

    assert :ok = await(fn -> if(Watch.watching?(session), do: nil, else: :ok) end)

    assert Enum.any?(
             watch_lines(session),
             &(&1["event"] == "stopped" and &1["reason"] == "deadline")
           )

    assert Session.watch(session) == nil
  end

  test "stop_watching_elia stops the watch and says whether there was one (MON-16, MON-17)" do
    {store, _plug} = elia()
    session = Session.begin()
    say(store, "chat-1", "hi")
    _pid = start_watch(session, "chat-1", settings(session, store))

    assert {:ok, said} = Unwatch.run(%{}, settings(session, store))
    assert said =~ "no longer followed"
    refute Watch.watching?(session)

    assert {:ok, nothing} = Unwatch.run(%{}, settings(session, store))
    assert nothing =~ "Nothing was being followed"
  end

  test "a watch a restart interrupted is resumed by the next call of its session (MON-2, MON-5)" do
    {store, _plug} = elia()
    session = Session.begin()
    on_exit(fn -> Watch.stop(session) end)

    say(store, "chat-1", "I started the work")

    settings = settings(session, store, elia_monitor_ms: 100_000, elia_watch_max_ms: 600_000)
    {:ok, pid} = Watch.start(session, "chat-1", settings)

    # The server restarts: the process goes without saying goodbye, and what it
    # knew stays on disk.
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 5_000
    refute Watch.watching?(session)
    assert %{"chat" => "chat-1"} = Session.watch(session)

    # The next call of the session starts it again, from the same point (MON-5):
    # what the caller was told is not told again, and what came after is. Its
    # stages are the fakes, so presenting the event — and the orchestrator
    # request before it (ORC-1) — reaches no vendor (HARNESS-5).
    {:ok, _call} =
      VoiceAssistant.Call.start("call-#{System.unique_integer([:positive])}", self(),
        session: session,
        tools: Keyword.put(settings, :elia_monitor_ms, 20),
        stt: FakeSTT.defaults(),
        llm: FakeLLM.defaults(),
        tts: FakeTTS.defaults()
      )

    assert :ok = await(fn -> if(Watch.watching?(session), do: :ok, else: nil) end)
    say(store, "chat-1", "and finished it")

    # The call that resumed it is the one told, and the event is presented once
    # (MON-12): it is a final of the transcript, and nothing is left kept.
    assert :ok =
             await(fn ->
               case Session.read(session) |> Enum.filter(&(&1["input"] == "event")) do
                 [] -> nil
                 [_line] -> :ok
               end
             end)

    assert :ok = await(fn -> if(Session.kept_events(session) == [], do: :ok, else: nil) end)
  end

  ## MON-10 to MON-15: an event in the conversation

  # MON-10: when an event is presented is the orchestrator's decision
  # (`specs/orchestrator.md`); this fake model answers none it can read, so the
  # event is presented by the fallback, the oldest event in a turn of its own
  # (ORC-9). A decision executed as given is `orchestrator_test.exs`.
  test "an event that arrives while a call is up is presented in a turn of its own by the fallback (MON-10, MON-15, MON-18, ORC-9)" do
    {_id, _pid, session} = start_call()

    line = event_line("the deploy finished")
    event = %{id: "e1", source: "news", chat: "chat-1", text: line["transcript"], line: line}

    Phoenix.PubSub.broadcast(VoiceAssistant.PubSub, "session:" <> session, {:watch_event, event})

    # MON-18: the page is told, and MON-15: the model is asked with the event's
    # text as the turn's transcript — once the orchestrator was asked (ORC-1)
    # and its answer fell back (ORC-9).
    assert_receive {:voice, {:log, %{source: "watch", kind: "event"}}}, 2_000
    assert_receive {:fake_llm, {:orchestrator, _, _}}, 2_000

    assert_receive {:voice,
                    {:log,
                     %{source: "orchestrator", kind: "decision", figures: %{"fallback" => _}}}},
                   2_000

    assert_receive {:fake_llm, {:request, messages, _}}, 5_000
    assert %{role: "user", content: text} = List.last(messages)
    assert text =~ "the deploy finished"
    assert_receive {:voice, {:audio, _frame}}, 5_000
  end

  test "an event kept while no call was up is told at the start of the next call (MON-11, MON-12)" do
    session = Session.begin()
    line = event_line("Elia found the bug")

    :ok =
      Session.keep_event(session, %{
        "id" => "kept-1",
        "source" => "news",
        "text" => line["transcript"],
        "at" => 1
      })

    {_id, _pid, ^session} = start_call(session: session)

    assert_receive {:fake_llm, {:request, messages, _}}, 5_000
    assert %{role: "user", content: text} = List.last(messages)
    assert text =~ "Elia found the bug"

    # MON-12: presented once — it leaves the session's kept events.
    assert :ok = await(fn -> if(Session.kept_events(session) == [], do: :ok, else: nil) end)
  end

  test "an event the call did not present is kept for the next call (MON-13, MON-14)" do
    {id, _pid, session} = start_call()
    :ok = Call.quiet(id)

    line = event_line("the tests pass")
    event = %{id: "e2", source: "news", chat: "chat-1", text: line["transcript"], line: line}
    Phoenix.PubSub.broadcast(VoiceAssistant.PubSub, "session:" <> session, {:watch_event, event})

    refute_receive {:fake_llm, {:request, _messages, _}}, 300

    # MON-13: the call's end puts it back among the session's kept events.
    Call.close(id)

    assert :ok = await(fn -> if(Session.kept_events(session) == [], do: nil, else: :ok) end)
    assert [kept] = Session.kept_events(session)
    assert kept["id"] == "e2"
  end

  ## the call, and the line an event is kept as

  defp event_line(text) do
    line =
      Session.line("watch", 0, "final", %{
        transcript: text,
        characters: String.length(text),
        input: "event",
        id: "e#{System.unique_integer([:positive])}",
        source: "news",
        chat: "chat-1"
      })

    line
  end

  defp start_call(opts \\ []) do
    id = "call-#{System.unique_integer([:positive])}"
    session = Keyword.get_lazy(opts, :session, &Session.begin/0)

    stages = [
      stt: FakeSTT.defaults(),
      llm: FakeLLM.defaults() ++ [notify: self()],
      tts: FakeTTS.defaults()
    ]

    {:ok, pid} =
      Call.start(id, self(), opts |> Keyword.merge(stages) |> Keyword.put(:session, session))

    on_exit(fn -> Call.close(id) end)
    {id, pid, session}
  end
end
