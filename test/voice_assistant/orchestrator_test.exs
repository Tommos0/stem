defmodule VoiceAssistant.OrchestratorTest do
  # One orchestrator decides what is presented (`specs/orchestrator.md`, ORC).
  # The snapshot, the request and the reading of an answer are tested on their
  # own; the call against the fake model, which answers an orchestrator request
  # with a decision checked in under `test/fixtures/orchestrator/` (its
  # `:orchestrator` option), so nothing here reaches a network or needs a key
  # (HARNESS-5).
  use ExUnit.Case, async: true

  alias VoiceAssistant.{
    Call,
    FakeLLM,
    FakeSTT,
    FakeTTS,
    Orchestrator,
    Recording,
    Session,
    TestAsyncTool,
    TestAudio
  }

  @task_call %{id: "call_1", name: "test_task", arguments: ~s({"text":"look it up"})}

  ## the snapshot and the request

  # ORC-3
  test "a snapshot carries the oldest pending things, bounded, and the call's situation (ORC-3)" do
    items =
      for n <- 1..7 do
        kind = if rem(n, 2) == 0, do: "event", else: "result"
        %{id: "#{kind}-#{n}", kind: kind, from: "src#{n}", at: 1_000 + n, text: "#{n} " <> long()}
      end

    situation = %{now: 5_000, user_at: 4_000, last_user: long(), last_reply: "short"}
    settings = [orchestrator_max_items: 3, orchestrator_text_chars: 10]

    snapshot = Orchestrator.snapshot(items, situation, settings)

    assert [%{id: "result-1"}, %{id: "event-2"}, %{id: "result-3"}] = snapshot.pending
    assert snapshot.more_pending == 4

    [first | _] = snapshot.pending
    assert first.kind == "result"
    assert first.from == "src1"
    assert first.pending_ms == 3_999
    assert String.length(first.text) == 10

    assert snapshot.since_user_spoke_ms == 1_000
    assert String.length(snapshot.last_user) == 10
    assert snapshot.last_reply == "short"

    # A user who has not spoken in this call has no time since.
    assert Orchestrator.snapshot([], %{now: 1, user_at: nil}, []).since_user_spoke_ms == nil

    # The configured bounds are the defaults the spec names.
    voice = Application.get_env(:voice_assistant, :voice)
    assert Orchestrator.max_items(voice) == 5
    assert Orchestrator.text_chars(voice) == 400
    assert Orchestrator.timeout_ms(voice) == 4_000
  end

  # ORC-4
  test "a request is the configured prompt and the snapshot, and offers no tools (ORC-4)" do
    snapshot = Orchestrator.snapshot([item("event-1", "event")], %{now: 10}, [])

    assert [%{role: "system", content: prompt}, %{role: "user", content: user}] =
             Orchestrator.messages(snapshot, orchestrator_prompt: "Decide.")

    assert prompt == "Decide."
    assert Orchestrator.request?(Orchestrator.messages(snapshot, []))
    refute Orchestrator.request?([%{role: "user", content: "hello"}])

    assert %{"pending" => [%{"id" => "event-1"}]} =
             Orchestrator.snapshot_of([%{role: "user", content: user}])

    # The configured prompt asks for the ids to present, possibly none, and a
    # reason, in the shape `decision/2` reads.
    configured = Orchestrator.prompt(Application.get_env(:voice_assistant, :voice))
    assert configured =~ ~s({"present": [ids], "reason": )
    assert configured =~ "nothing yet"

    # The request is the call's model, with any tools the settings carried
    # taken out.
    settings =
      FakeLLM.defaults() ++
        [notify: self(), orchestrator: ~s({"present": [], "reason": "later"}), tools: [%{}]]

    assert {:ok, answer} =
             Orchestrator.ask(FakeLLM, Orchestrator.messages(snapshot, []), settings)

    assert answer =~ ~s("reason": "later")
    assert_receive {:fake_llm, {:orchestrator, _messages, _task}}
    refute_received {:fake_llm, {:tools, _}}
  end

  # ORC-8
  test "a decision presents what is still pending, in the order it became pending, and skips the rest (ORC-5, ORC-8)" do
    items = [item("result-1", "result"), item("event-3", "event"), item("result-4", "result")]

    assert [%{id: "result-1"}, %{id: "result-4"}] =
             Orchestrator.choose(["result-4", "result-2", "result-1"], items)

    assert [] = Orchestrator.choose(["event-9"], items)
  end

  # ORC-9
  test "an answer is a decision only when it is one about the snapshot (ORC-4, ORC-9)" do
    snapshot =
      Orchestrator.snapshot([item("result-1", "result"), item("event-2", "event")], %{now: 1}, [])

    assert {:ok, %{present: ["event-2"], reason: "news"}} =
             Orchestrator.decision(~s({"present": ["event-2"], "reason": "news"}), snapshot)

    assert {:ok, %{present: [], reason: nil}} =
             Orchestrator.decision(~s({"present": []}), snapshot)

    # A fence or a sentence around the object is read through.
    fenced = File.read!("test/fixtures/orchestrator/present_result_fenced.md")
    assert {:ok, %{present: ["result-1"]}} = Orchestrator.decision(fenced, snapshot)

    for bad <- [
          "Sure, tell them.",
          "{not json}",
          ~s(["event-2"]),
          ~s({"reason": "no list"}),
          ~s({"present": "event-2"}),
          ~s({"present": [{"id": "event-2"}]}),
          ~s({"present": ["event-9"], "reason": "unknown"})
        ] do
      assert {:error, why} = Orchestrator.decision(bad, snapshot), bad
      assert is_binary(why)
    end
  end

  # ORC-9
  test "the fixed policy is the oldest event, else the oldest result (ORC-9)" do
    result = item("result-1", "result")
    first = item("event-2", "event")
    second = item("event-3", "event")

    assert Orchestrator.fallback([result, first, second]) == first
    assert Orchestrator.fallback([result, item("result-4", "result")]) == result
    assert Orchestrator.fallback([]) == nil
  end

  ## the call

  # ORC-1, ORC-2, ORC-6
  test "one request per opportunity, none while busy, and a decision of none starts nothing (ORC-1, ORC-2, ORC-6, ASYNC-6)" do
    {id, pid, _session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(orchestrator: {:fixture, "present_none.json"}),
        tts: [audio: TestAudio.tone(600)]
      )

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:state, :speaking}}, 2_000

    # ORC-1: the result arrives while a reply is in flight — the call is not
    # free, so nothing is asked.
    send(task, {:go, "the answer"})
    await_result_line()
    refute_receive {:fake_llm, {:orchestrator, _, _}}, 100

    # ORC-2: the call becomes free with it pending — one request, to the call's
    # model, carrying it.
    assert_receive {:voice, {:timing, _}}, 5_000
    flush_requests()
    assert_receive {:fake_llm, {:orchestrator, messages, _}}, 2_000
    assert [%{role: "system", content: prompt}, _snapshot] = messages
    assert prompt == Orchestrator.prompt(Application.get_env(:voice_assistant, :voice))

    snapshot = Orchestrator.snapshot_of(messages)

    assert [%{"id" => "result-1", "kind" => "result", "from" => "test_task"} = pending] =
             snapshot["pending"]

    assert pending["text"] =~ "answered: the answer"
    assert snapshot["more_pending"] == 0
    assert snapshot["last_user"] == "look it up"
    assert snapshot["last_reply"] =~ "under way"
    assert is_integer(snapshot["since_user_spoke_ms"])

    # ORC-6: none — no turn, the result stays pending, and no request is made
    # again until the next opportunity.
    assert_receive {:voice, {:log, %{source: "orchestrator", kind: "decision"}}}, 2_000
    refute_receive {:fake_llm, {:orchestrator, _, _}}, 300
    refute_received {:fake_llm, {:request, _, _}}
    assert [%{name: "test_task"}] = :sys.get_state(pid).results
    assert Call.state(id) == :listening

    # It is handed to the user's next turn (ASYNC-7).
    Call.text(id, "what did you find?")
    messages = await_request(&(List.last(&1).content == "what did you find?"))
    assert %{role: "user", content: result} = Enum.at(messages, -2)
    assert result =~ "answered: the answer"
    assert :sys.get_state(pid).results == []
  end

  # ORC-5
  test "a decision naming several presents them in one turn, in the order they became pending (ORC-5, MON-10)" do
    {id, pid, session} =
      start_call(
        llm: [orchestrator: {:fixture, "present_both.json"}],
        tts: [audio: TestAudio.tone(600)]
      )

    Call.text(id, "hello")
    assert_receive {:voice, {:state, :speaking}}, 2_000

    # Two events arrive while the reply is in flight: they wait for the call.
    broadcast(session, event("ev-a", "the deploy finished"))
    broadcast(session, event("ev-b", "the tests pass"))
    assert_receive {:voice, {:timing, _}}, 5_000

    assert_receive {:fake_llm, {:orchestrator, messages, _}}, 2_000

    assert ["event-1", "event-2"] =
             Enum.map(Orchestrator.snapshot_of(messages)["pending"], & &1["id"])

    # The decision names them newest first; the turn tells them oldest first,
    # one turn for both.
    messages = await_request(&(List.last(&1).content =~ "the tests pass"))
    assert List.last(messages).content =~ ~r/the deploy finished.*\n\n.*the tests pass/s

    assert_receive {:voice, {:audio, _}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000
    refute_received {:fake_llm, {:request, _, _}}

    # Both left the pending events, as a presented one does (MON-12).
    state = :sys.get_state(pid)
    assert state.events == []
    assert state.orchestrator == nil
  end

  # ORC-5
  test "a decision naming a result presents it as its turn's transcript (ORC-5, ASYNC-6)" do
    {id, pid, _session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(orchestrator: {:fixture, "present_result_fenced.md"})
      )

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000

    send(task, {:go, "the answer"})
    assert_receive {:fake_llm, {:orchestrator, _, _}}, 2_000

    messages = await_request(&(List.last(&1).content =~ "answered: the answer"))
    assert %{role: "user"} = List.last(messages)
    assert_receive {:voice, {:log, %{kind: "task", figures: %{"event" => "presented"}}}}, 2_000
    assert :sys.get_state(pid).results == []
  end

  # ORC-7, ORC-11
  test "a request is cancelled when the user types, its answer never lands, and the user's turn does not wait (ORC-7, ORC-11)" do
    session = session_with_events(["the deploy finished"])

    {id, pid, ^session} =
      start_call(
        session: session,
        llm: [orchestrator: {:delay, 300, {:fixture, "present_first.json"}}],
        tts: [audio: TestAudio.tone(1_000)]
      )

    # ORC-11: the request is outstanding and the call is not in a turn: no
    # audio, no reply in flight.
    assert_receive {:fake_llm, {:orchestrator, _, request}}, 2_000
    ref = Process.monitor(request)
    assert Call.state(id) == :idle
    refute_receive {:voice, {:audio, _}}, 100

    # The user types: their turn starts at once …
    Call.text(id, "hello")
    assert_receive {:fake_llm, {:request, messages, _}}, 1_000
    assert List.last(messages).content == "hello"

    # … and the request is cancelled, its process gone, its answer never read.
    assert_receive {:voice, {:log, %{source: "orchestrator", kind: "cancelled"}}}, 1_000
    assert_receive {:DOWN, ^ref, :process, ^request, :killed}, 1_000
    refute_receive {:voice, {:log, %{source: "orchestrator", kind: "decision"}}}, 400
    assert [_still_pending] = :sys.get_state(pid).events

    # The turn ends, and the call free again is the next opportunity (ORC-2).
    assert_receive {:voice, {:timing, _}}, 5_000
    assert_receive {:fake_llm, {:orchestrator, _, _}}, 2_000
    assert_receive {:voice, {:log, %{source: "orchestrator", kind: "decision"}}}, 2_000
    messages = await_request(&(List.last(&1).content =~ "the deploy finished"))
    assert messages != []
  end

  # ORC-7
  test "a request is cancelled when the user starts to speak (ORC-7)" do
    session = session_with_events(["the deploy finished"])
    {id, pid, ^session} = start_call(session: session, llm: [orchestrator: :never])

    assert_receive {:fake_llm, {:orchestrator, _, request}}, 2_000
    ref = Process.monitor(request)

    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:log, %{source: "orchestrator", kind: "cancelled"}}}, 1_000
    assert_receive {:DOWN, ^ref, :process, ^request, :killed}, 1_000
    assert :sys.get_state(pid).orchestrator == nil
  end

  # ORC-9
  test "a timeout, a malformed answer, an unknown id and a failed request fall back to the oldest event (ORC-9, MON-10)" do
    cases = [
      {"timeout", :never},
      {"malformed", {:fixture, "not_a_decision.txt"}},
      {"malformed", {:fixture, "unknown_id.json"}},
      {"failure", {:error, :boom}}
    ]

    for {cause, answer} <- cases do
      session = session_with_events(["first news", "second news"])

      {id, pid, ^session} =
        start_call(
          session: session,
          llm: [orchestrator: answer],
          voice: [orchestrator_timeout_ms: 150]
        )

      assert_receive {:voice,
                      {:log,
                       %{
                         source: "orchestrator",
                         kind: "decision",
                         figures: %{"fallback" => ^cause}
                       }}},
                     2_000

      # The oldest event, in a turn of its own.
      messages = await_request(&(List.last(&1).content =~ "news"))
      assert List.last(messages).content =~ "first news"
      refute List.last(messages).content =~ "second news"
      assert_receive {:voice, {:timing, _}}, 5_000

      # The other one is the next opportunity's.
      messages = await_request(&(List.last(&1).content =~ "second news"))
      assert messages != []
      assert_receive {:voice, {:timing, _}}, 5_000
      assert :sys.get_state(pid).events == []
      Call.close(id)
      flush()
    end
  end

  # ORC-10
  test "a turn started from a decision is spoken, written and interruptible, and ends listening (ORC-10)" do
    session = session_with_events(["the deploy finished"])

    {id, _pid, ^session} =
      start_call(
        session: session,
        llm: [orchestrator: {:fixture, "present_first.json"}, deltas: ["One. Two. Three."]],
        tts: [audio: TestAudio.tone(400)]
      )

    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _}}, 1_000

    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 1_000
    assert_receive {:voice, {:state, :listening}}, 1_000

    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _}}, 10_000
    assert Call.state(id) == :listening

    # Its reply was written as any reply is.
    assert Enum.any?(Session.read(session), &(&1["kind"] == "reply"))
  end

  # ORC-11
  test "a request writes nothing to the transcript and is not a turn (ORC-11)" do
    session = session_with_events(["the deploy finished"])

    {id, pid, ^session} =
      start_call(session: session, llm: [orchestrator: {:fixture, "present_none.json"}])

    assert_receive {:voice, {:log, %{source: "orchestrator", kind: "decision"}}}, 2_000
    _ = :sys.get_state(pid)

    lines = Session.read(session)
    refute Enum.any?(lines, &(inspect(&1) =~ "orchestrator"))
    refute Enum.any?(lines, &(&1["kind"] in ["reply", "timing"]))
    refute_received {:voice, {:audio, _}}
    assert :sys.get_state(pid).turn == 0
    assert Call.state(id) == :idle
  end

  # ORC-12
  test "a request, its decision and a fallback with its cause are logged and recorded (ORC-12)" do
    session = session_with_events(["the deploy finished", "the tests pass"])

    {id, pid, ^session} =
      start_call(session: session, llm: [orchestrator: {:fixture, "present_first.json"}])

    # ORC-12, VIEW-17: the request is the page's own message, with the messages it
    # was asked with — the prompt and the snapshot — and the figures it is about.
    assert_receive {:voice, {:request, %{source: "orchestrator", messages: messages} = request}},
                   2_000

    assert [%{role: "system"} | _] = messages
    assert request.figures[:pending] == 2
    assert Map.has_key?(request.figures, :snapshot)

    assert_receive {:voice,
                    {:log,
                     %{source: "orchestrator", kind: "decision", text: text, figures: decision}}},
                   2_000

    assert text == "present event-1"
    assert decision["reason"] =~ "deploy"
    assert is_integer(decision["ms"])
    refute Map.has_key?(decision, "fallback")

    # The second event's opportunity falls back: the fixture names event-1,
    # which that snapshot does not hold.
    assert_receive {:voice,
                    {:log,
                     %{
                       source: "orchestrator",
                       kind: "decision",
                       figures: %{"fallback" => "malformed"}
                     }}},
                   5_000

    assert_receive {:voice, {:timing, _}}, 5_000

    rec = :sys.get_state(pid).rec
    ref = Process.monitor(rec)
    Call.close(id)
    assert_receive {:DOWN, ^ref, :process, ^rec, :normal}, 2_000

    events =
      [Recording.dir(session, id), "events.ndjson"]
      |> Path.join()
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)
      |> Enum.filter(&(&1["source"] == "orchestrator"))

    assert [first_request | _] = Enum.filter(events, &(&1["kind"] == "request"))

    assert [%{"id" => "event-1", "kind" => "event"}, %{"id" => "event-2"}] =
             first_request["figures"]["snapshot"]["pending"]

    # REC-9, REC-17: the record keeps the messages the request was asked with,
    # which is what the page shows of it (VIEW-14).
    assert [%{"role" => "system"} | _] = first_request["figures"]["messages"]

    assert [decided, fallback] = Enum.filter(events, &(&1["kind"] == "decision"))
    assert decided["figures"]["present"] == ["event-1"]
    assert decided["figures"]["reason"] =~ "deploy"
    assert is_integer(decided["figures"]["ms"])
    assert fallback["figures"]["fallback"] == "malformed"
    assert fallback["figures"]["present"] == ["event-2"]
  end

  ## helpers

  defp long, do: String.duplicate("word ", 40)

  defp item(id, kind), do: %{id: id, kind: kind, from: "src", at: 0, text: id <> " text"}

  defp event(id, text) do
    line =
      Session.line("watch", 0, "final", %{
        transcript: text,
        characters: String.length(text),
        input: "event",
        id: id,
        source: "news",
        chat: "chat-1"
      })

    %{id: id, source: "news", chat: "chat-1", text: text, line: line}
  end

  defp broadcast(session, event),
    do:
      Phoenix.PubSub.broadcast(
        VoiceAssistant.PubSub,
        "session:" <> session,
        {:watch_event, event}
      )

  # A session whose watch kept these events while no call was up (MON-11): the
  # call that starts in it has them pending, oldest first, from its start.
  defp session_with_events(texts) do
    session = Session.begin()

    texts
    |> Enum.with_index(1)
    |> Enum.each(fn {text, n} ->
      :ok =
        Session.keep_event(session, %{
          "id" => "kept-#{n}",
          "source" => "news",
          "text" => text,
          "at" => n
        })
    end)

    session
  end

  defp task_tools(extra),
    do: [granted: ["test:task"], tools: [TestAsyncTool], notify: self()] ++ extra

  defp task_llm(extra) do
    Keyword.merge(
      [
        deltas: [],
        tool_call: @task_call,
        stop_reason: :tool_calls,
        then_deltas: ["It is under way."]
      ],
      extra
    )
  end

  defp start_call(opts) do
    id = "call-#{System.unique_integer([:positive])}"
    session = Keyword.get_lazy(opts, :session, &Session.begin/0)

    stages = [
      stt: Keyword.merge(FakeSTT.defaults(), Keyword.get(opts, :stt, [])),
      llm: FakeLLM.defaults() |> Keyword.merge(notify: self()) |> Keyword.merge(opts[:llm] || []),
      tts: Keyword.merge(FakeTTS.defaults(), Keyword.get(opts, :tts, []))
    ]

    {:ok, pid} =
      Call.start(id, self(), opts |> Keyword.merge(stages) |> Keyword.put(:session, session))

    on_exit(fn -> Call.close(id) end)
    {id, pid, session}
  end

  defp await_result_line do
    assert_receive {:voice, {:log, %{kind: "task", figures: %{"event" => "result"}}}}, 2_000
  end

  # The next request of a turn that the match accepts; requests of turns before
  # it, still in the mailbox, are passed over.
  defp await_request(match) do
    receive do
      {:fake_llm, {:request, messages, _}} ->
        if match.(messages), do: messages, else: await_request(match)
    after
      5_000 -> flunk("no request the match accepts")
    end
  end

  defp flush_requests do
    receive do
      {:fake_llm, {:request, _, _}} -> flush_requests()
    after
      0 -> :ok
    end
  end

  defp flush do
    receive do
      {:voice, _} -> flush()
      {:fake_llm, _} -> flush()
      {:DOWN, _, _, _, _} -> flush()
    after
      0 -> :ok
    end
  end
end
