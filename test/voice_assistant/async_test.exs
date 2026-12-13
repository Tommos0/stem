defmodule VoiceAssistant.AsyncTest do
  # Background tasks, their results and silence mode
  # (`specs/async-conversation.md`, ASYNC). Every stage is the tests' fake and
  # the task is `VoiceAssistant.TestAsyncTool`, so nothing here reaches a network
  # or needs a key (HARNESS-5).
  #
  # Which pending result is said when the call is free is the orchestrator's
  # decision (ASYNC-6, `specs/orchestrator.md`). The fake model here is given no
  # `:orchestrator` answer, so it answers that request with a text that is not a
  # decision and the call falls back to the fixed policy — the oldest result, in
  # a turn of its own (ORC-9). That fallback is what these tests see; a decision
  # executed as the model gave it is `orchestrator_test.exs`.
  use ExUnit.Case, async: true

  alias VoiceAssistant.{
    Call,
    FakeLLM,
    FakeSTT,
    FakeTTS,
    Session,
    TestAsyncTool,
    TestAudio
  }

  alias VoiceAssistant.Tools.Quiet

  @task_call %{id: "call_1", name: "test_task", arguments: ~s({"text":"look it up"})}

  ## a tool that works in the background

  test "a background task answers the model at once, and its result arrives later (ASYNC-1, ASYNC-2, TOOL-9)" do
    {id, _pid, _session} =
      start_call(
        tools: task_tools(hold: true, tool_timeout_ms: 50),
        llm: task_llm()
      )

    Call.text(id, "look it up")

    assert_receive {:tool_run, %{name: "test_task", pid: task}}, 2_000

    # ASYNC-2: the model is answered that the task has started, and not with
    # what it found.
    assert_receive {:fake_llm, {:request, _first, _}}, 2_000
    assert_receive {:fake_llm, {:request, second, _}}, 2_000
    assert %{role: "tool", content: started} = List.last(second)
    assert started =~ "test_task has started in the background"
    refute started =~ "the task's answer"

    # The turn ends with the model's reply, while the task is still working.
    assert_receive {:voice, {:timing, _ms}}, 5_000

    # TOOL-9: the turn's tool deadline does not cut a background task off.
    ref = Process.monitor(task)
    refute_receive {:DOWN, ^ref, :process, ^task, _}, 200

    # ASYNC-1, ASYNC-6: its result arrives later, and is a turn of its own — the
    # fallback's (ORC-9), as this fake model answers no decision.
    send(task, :go)
    assert_receive {:DOWN, ^ref, :process, ^task, :normal}, 2_000
    assert_receive {:fake_llm, {:request, messages, _}}, 2_000
    assert %{role: "user", content: result} = List.last(messages)
    assert result =~ ~s(The background task test_task with {"text":"look it up"} answered)
    assert result =~ "the task's answer"
    assert_receive {:voice, {:audio, _frame}}, 2_000
  end

  test "a barge-in and the end of the turn leave a task running, and the call's end stops it (ASYNC-3)" do
    {id, _pid, _session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(then_deltas: ["One. Two. Three."]),
        tts: [audio: TestAudio.tone(400)]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:tool_run, %{pid: task}}, 2_000
    ref = Process.monitor(task)

    # A barge-in over the reply shuts the utterance down ...
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _}}, 1_000
    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 1_000

    # ... and not the task.
    refute_receive {:DOWN, ^ref, :process, ^task, _}, 100

    # The turn after it ends, and the task is still running.
    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _}}, 5_000
    refute_receive {:DOWN, ^ref, :process, ^task, _}, 100

    # The call's end stops it.
    Call.close(id)
    assert_receive {:DOWN, ^ref, :process, ^task, _}, 2_000
  end

  test "a result is pending, written once as a task final, and a spoken final still has no input (ASYNC-4, ASYNC-5, CONV-12)" do
    {id, pid, session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(),
        tts: [audio: TestAudio.tone(600)]
      )

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:state, :speaking}}, 2_000

    # The result arrives while the reply is in flight, so it waits (ASYNC-4).
    send(task, {:go, "found three hotels"})

    assert_receive {:voice,
                    {:log,
                     %{source: "task", kind: "task", figures: %{"event" => "result"} = figures}}},
                   2_000

    assert figures["name"] == "test_task"
    assert figures["outcome"] == "answered"

    assert [%{name: "test_task", outcome: :answered, text: text}] = :sys.get_state(pid).results
    assert text =~ "found three hotels"

    # ASYNC-5, CONV-12: it is in the transcript the moment it arrives.
    assert [line] = task_finals(session)
    assert line["transcript"] == text
    assert line["name"] == "test_task"
    assert line["outcome"] == "answered"

    # And once presented, it is still there once — no second line was written
    # for the turn that presented it.
    await_request(&(List.last(&1) == %{role: "user", content: text}))
    assert_receive {:voice, {:timing, _}}, 5_000
    assert_receive {:voice, {:timing, _}}, 5_000
    assert [_one] = task_finals(session)

    # The final the user spoke carries no input at all (CONV-11, CONV-12).
    assert [spoken] =
             Enum.filter(Session.read(session), &(&1["kind"] == "final" and &1["input"] == nil))

    assert spoken["transcript"] =~ "heard"
  end

  test "results wait in the order they arrive (ASYNC-4)" do
    # A call with no session keeps no history, so the fake model asks for the
    # task again on every turn: two turns, two tasks.
    {id, pid, _session} =
      start_call(session: :none, tools: task_tools(hold: true), llm: task_llm())

    Call.text(id, "first")
    assert_receive {:tool_run, %{pid: first}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000

    Call.text(id, "second")
    assert_receive {:tool_run, %{pid: second}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000

    # Silenced, so both results wait (ASYNC-9).
    :ok = Call.quiet(id)

    # The second task answers before the first.
    send(second, {:go, "answer two"})
    await_result_line()
    send(first, {:go, "answer one"})
    await_result_line()
    assert [two, one] = :sys.get_state(pid).results
    assert two.text =~ "answer two"
    assert one.text =~ "answer one"
  end

  ## when a result is spoken

  test "a result is not spoken while the user is speaking, and the next turn is handed it (ASYNC-6, ASYNC-7)" do
    {id, pid, _session} = start_call(tools: task_tools(hold: true), llm: task_llm())

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000
    flush_requests()

    # The user starts to speak — over what is left of the reply's echo, so
    # louder than it (TURN-16) — and the result arrives while they do.
    flush()
    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:log, %{kind: "speech", figures: %{"event" => "start"}}}}, 1_000
    send(task, {:go, "the answer"})
    await_result_line()

    # No turn was started for it over the user's speech.
    refute_receive {:fake_llm, {:request, _, _}}, 100

    # The user's turn is the next turn, and its request carries the result in
    # front of what the user said (ASYNC-7).
    TestAudio.feed(id, TestAudio.silence(120))
    messages = await_request(&(List.last(&1).content =~ "heard"))
    assert %{role: "user", content: result} = Enum.at(messages, -2)
    assert result =~ "answered: the answer"

    # It left the pending results with that turn, so it is not presented again.
    assert :sys.get_state(pid).results == []
    assert_receive {:voice, {:timing, _}}, 5_000
    refute_receive {:fake_llm, {:request, _, _}}, 200
  end

  test "a result is not spoken over a reply in flight, and is spoken when the call is free, by the fallback here (ASYNC-6, ASYNC-7, ORC-9)" do
    {id, pid, _session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(),
        tts: [audio: TestAudio.tone(600)]
      )

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:state, :speaking}}, 2_000
    flush_requests()

    send(task, {:go, "the answer"})
    await_result_line()
    refute_receive {:fake_llm, {:request, _, _}}, 100

    # The reply ends, the orchestrator is asked and answers no decision, and the
    # fixed policy starts a turn for the result (ASYNC-6, ORC-9): its transcript
    # is the result, and it is what the model is asked with (ASYNC-7).
    assert_receive {:fake_llm, {:orchestrator, _, _}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000
    messages = await_request(&(List.last(&1).content =~ "answered: the answer"))
    assert %{role: "user"} = List.last(messages)
    assert_receive {:voice, {:audio, _}}, 2_000
    assert :sys.get_state(pid).results == []
  end

  test "a turn started for a result is interruptible, and ends listening (ASYNC-8)" do
    {id, _pid, _session} =
      start_call(
        tools: task_tools(hold: true),
        llm: task_llm(then_deltas: ["One. Two. Three."]),
        tts: [audio: TestAudio.tone(400)]
      )

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:timing, _}}, 10_000
    flush()

    send(task, :go)
    assert_receive {:voice, {:log, %{kind: "task", figures: %{"event" => "presented"}}}}, 2_000
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _}}, 1_000

    TestAudio.feed(id, TestAudio.barge_in(60))
    assert_receive {:voice, {:interrupted, %{reason: :barge_in}}}, 1_000
    assert_receive {:voice, {:state, :listening}}, 1_000

    TestAudio.feed(id, TestAudio.silence(120))
    assert_receive {:voice, {:timing, _}}, 10_000
    assert Call.state(id) == :listening
  end

  ## silence mode

  test "a quiet phrase turns silence on before any audio of its turn (ASYNC-10, ASYNC-11)" do
    {id, pid, session} = start_call(stt: [reply: fn _, _ -> {:ok, "Wees stil, alsjeblieft."} end])

    # Silence mode is off when the call starts (ASYNC-9).
    refute :sys.get_state(pid).silent?

    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice, {:final, _}}, 2_000

    assert_receive {:voice,
                    {:log, %{kind: "silence", figures: %{"silence" => "on", "by" => "spoken"}}}},
                   1_000

    # The turn runs to its end, and not one frame of its reply is written.
    assert_receive {:voice, {:timing, _}}, 5_000
    refute_received {:voice, {:audio, _}}
    assert :sys.get_state(pid).silent?

    # A final that holds no quiet phrase turns it off again.
    stt_reply(pid, fn _, _ -> {:ok, "Still there? Tell me the time."} end)
    TestAudio.feed(id, TestAudio.tone(60))
    TestAudio.feed(id, TestAudio.silence(120))

    assert_receive {:voice,
                    {:log, %{kind: "silence", figures: %{"silence" => "off", "by" => "spoken"}}}},
                   2_000

    assert_receive {:voice, {:audio, _}}, 2_000

    kinds = session |> Session.read() |> Enum.filter(&(&1["kind"] == "silence"))
    assert [%{"on" => true}, %{"on" => false}] = kinds
  end

  test "a reply being spoken stops at once when silence turns on (ASYNC-10)" do
    {id, pid, _session} = start_call(tts: [audio: TestAudio.tone(1_000)])

    Call.text(id, "tell me a long story")
    assert_receive {:voice, {:state, :speaking}}, 2_000
    assert_receive {:voice, {:audio, _}}, 2_000

    # Silence turns on while the reply is being spoken: the page is told to drop
    # what it holds, and not one frame more is written.
    :ok = Call.quiet(id)
    await_silence_line("on", "tool")
    assert_receive {:voice, {:interrupted, %{reason: :quiet}}}, 1_000
    refute_receive {:voice, {:audio, _}}, 300

    # The reply ends without its audio, and the call is listening again.
    assert_receive {:voice, {:timing, _}}, 2_000
    assert :sys.get_state(pid).silent?
    assert Call.state(id) == :listening
  end

  test "the quiet tool turns silence on and tells the model nothing more is spoken (ASYNC-13)" do
    {id, pid, _session} =
      start_call(
        tools: [granted: ["voice:quiet"], tools: [Quiet]],
        llm: [
          deltas: [],
          tool_call: %{id: "call_q", name: "quiet", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["Never heard."],
          notify: self()
        ],
        tts: [audio: TestAudio.tone(1_000)]
      )

    Call.text(id, "please stop talking")

    await_silence_line("on", "tool")
    assert :sys.get_state(pid).silent?

    # The tool told the model that nothing more is said, and what it answered
    # is not spoken (ASYNC-10).
    messages = await_request(&match?(%{role: "tool"}, List.last(&1)))
    assert List.last(messages).content =~ "nothing more is spoken until the user speaks again"

    assert_receive {:voice, {:timing, _}}, 5_000
    refute_received {:voice, {:audio, _}}
  end

  test "a result is held while silent, and a typed message lifts silence and is handed it (ASYNC-9, ASYNC-12, ASYNC-7)" do
    {id, _pid, _session} = start_call(tools: task_tools(hold: true), llm: task_llm())

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    assert_receive {:voice, {:timing, _}}, 5_000
    flush()

    # A typed quiet phrase turns silence on, as a spoken one does (ASYNC-12).
    Call.text(id, "Stil ff")
    assert_silence_line("on", "typed")
    assert_receive {:voice, {:timing, _}}, 5_000
    flush_requests()

    # The result arrives while silent: it is kept, and no turn is started.
    send(task, {:go, "the answer"})
    await_result_line()
    refute_receive {:fake_llm, {:request, _, _}}, 200
    refute_received {:voice, {:audio, _}}

    # A typed message lifts silence, and its turn is handed the result.
    Call.text(id, "what did you find?")
    assert_silence_line("off", "typed")
    assert_receive {:fake_llm, {:request, messages, _}}, 2_000
    assert List.last(messages) == %{role: "user", content: "what did you find?"}
    assert %{role: "user", content: result} = Enum.at(messages, -2)
    assert result =~ "answered: the answer"
    assert_receive {:voice, {:audio, _}}, 2_000
  end

  ## the task deadline

  test "a task past its deadline is stopped and presented as a timeout (ASYNC-14)" do
    {id, _pid, _session} =
      start_call(tools: task_tools(never: true, task_timeout_ms: 150), llm: task_llm())

    Call.text(id, "look it up")
    assert_receive {:tool_run, %{pid: task}}, 2_000
    ref = Process.monitor(task)

    assert_receive {:DOWN, ^ref, :process, ^task, :killed}, 2_000

    assert_receive {:voice,
                    {:log, %{kind: "task", figures: %{"event" => "result", "outcome" => outcome}}}},
                   2_000

    assert outcome == "timed_out"

    # Presented as any result is: a turn of its own once the call is free.
    messages = await_request(&(List.last(&1).content =~ "timed out after"))
    assert %{role: "user", content: result} = List.last(messages)
    assert result =~ "The background task test_task"
  end

  ## the log and the transcript

  test "a task's start and result and each change of silence are logged and written (ASYNC-15)" do
    {id, _pid, session} = start_call(tools: task_tools(), llm: task_llm())

    Call.text(id, "look it up")

    assert_receive {:voice,
                    {:log,
                     %{source: "task", kind: "task", text: "start test_task", figures: start}}},
                   2_000

    assert start["event"] == "start"

    assert_receive {:voice,
                    {:log,
                     %{
                       source: "task",
                       kind: "task",
                       text: "answered test_task" <> _,
                       figures: done
                     }}},
                   2_000

    assert done["outcome"] == "answered"

    assert_receive {:voice, {:log, %{kind: "task", figures: %{"event" => "presented"}}}}, 5_000
    assert_receive {:voice, {:timing, _}}, 5_000

    :ok = Call.quiet(id)
    assert_silence_line("on", "tool")

    lines = Session.read(session)

    assert [%{"event" => "start", "name" => "test_task", "id" => "call_1"}] =
             Enum.filter(lines, &(&1["kind"] == "task"))

    assert [%{"outcome" => "answered"}] = task_finals(session)
    assert [%{"on" => true, "by" => "tool"}] = Enum.filter(lines, &(&1["kind"] == "silence"))
  end

  ## helpers

  defp task_tools(extra \\ []),
    do: [granted: ["test:task"], tools: [TestAsyncTool], notify: self()] ++ extra

  defp task_llm(extra \\ []) do
    Keyword.merge(
      [
        deltas: [],
        tool_call: @task_call,
        stop_reason: :tool_calls,
        then_deltas: ["It is under way."],
        notify: self()
      ],
      extra
    )
  end

  defp start_call(opts) do
    id = "call-#{System.unique_integer([:positive])}"
    session = Keyword.get_lazy(opts, :session, &Session.begin/0)

    stages = [
      stt: Keyword.merge(FakeSTT.defaults(), Keyword.get(opts, :stt, [])),
      llm: Keyword.merge(FakeLLM.defaults(), Keyword.get(opts, :llm, [])),
      tts: Keyword.merge(FakeTTS.defaults(), Keyword.get(opts, :tts, []))
    ]

    {:ok, pid} =
      Call.start(id, self(), opts |> Keyword.merge(stages) |> Keyword.put(:session, session))

    on_exit(fn -> Call.close(id) end)
    {id, pid, session}
  end

  # The fake recogniser's answer for the call's next utterance: the stage is
  # opened per utterance with the call's settings, so changing them is enough.
  defp stt_reply(pid, reply) do
    :sys.replace_state(pid, fn state ->
      %{state | stt_settings: Keyword.put(state.stt_settings, :reply, reply)}
    end)
  end

  defp task_finals(session) do
    session |> Session.read() |> Enum.filter(&(&1["kind"] == "final" and &1["input"] == "task"))
  end

  defp assert_silence_line(on, by) do
    assert_receive {:voice,
                    {:log, %{kind: "silence", figures: %{"silence" => ^on, "by" => ^by}}}},
                   2_000
  end

  # Everything the socket was told up to the silence line, dropped on the way:
  # what is asserted after it is what the call wrote once silence was on.
  defp await_silence_line(on, by) do
    receive do
      {:voice, {:log, %{kind: "silence", figures: %{"silence" => ^on, "by" => ^by}}}} -> :ok
      {:voice, _other} -> await_silence_line(on, by)
    after
      2_000 -> flunk("no silence line turning it #{on} by #{by}")
    end
  end

  # The line a task's result is logged with, which the call sends as it takes
  # the result in: once it is here, the call's state holds the result.
  defp await_result_line do
    assert_receive {:voice, {:log, %{kind: "task", figures: %{"event" => "result"}}}}, 2_000
  end

  # The next request the fake model is asked with that the match accepts:
  # requests of turns before it, still in the mailbox, are passed over.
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
      {:fake_llm, _} -> flush_requests()
    after
      0 -> :ok
    end
  end

  defp flush do
    receive do
      {:voice, _} -> flush()
      {:fake_llm, _} -> flush()
    after
      0 -> :ok
    end
  end
end
