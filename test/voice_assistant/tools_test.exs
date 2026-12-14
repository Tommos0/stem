defmodule VoiceAssistant.ToolsTest do
  # The tools a call offers and the loop that runs them (TOOL-1, TOOL-2, TOOL-3,
  # TOOL-5, TOOL-8): what the model is offered, what a tool it asks for is
  # answered with, what a tool that runs too long leaves behind, and how much of
  # a result the model is given.
  #
  # Not async: TOOL-2 is a grant that changes while a call is running, which
  # lives in global configuration, so these tests put it back as they found it
  # rather than running beside others.
  use ExUnit.Case, async: false

  alias VoiceAssistant.{Call, FakeLLM, FakeSTT, FakeTTS, Pipeline, TestTool, Tools}
  alias VoiceAssistant.Tools.Clock

  setup do
    original = Application.get_env(:voice_assistant, :tools)

    on_exit(fn ->
      if original,
        do: Application.put_env(:voice_assistant, :tools, original),
        else: Application.delete_env(:voice_assistant, :tools)
    end)

    :ok
  end

  test "the tools offered are the ones the grant covers, and no others (TOOL-1)" do
    assert Tools.offered(Tools.settings(granted: [])) == []

    assert [schema] = Tools.offered(Tools.settings(granted: ["clock:read"]))
    assert schema["type"] == "function"
    assert schema["function"]["name"] == "get_time"

    # Two tools, one capability each: the grant covers one, so the offer is that
    # one — the other tool is not offered at all.
    both = Tools.settings(granted: ["test:tool"], tools: [Clock, TestTool])
    assert Enum.map(Tools.offered(both), & &1["function"]["name"]) == ["test_tool"]
  end

  test "the request carries the tools the call offers, and carries none when it grants none (TOOL-1)" do
    # The call's own grant rather than the build's, so what this asserts does not
    # move when the shipped grant does (TOOL-1, TOOL-2).
    {id, _pid} = start_call(tools: [granted: ["clock:read"]], llm: [notify: self()])
    Call.text(id, "what time is it?")

    assert_receive {:fake_llm, {:request, _messages, _task}}, 2_000
    assert_receive {:fake_llm, {:tools, [schema]}}, 2_000
    assert schema["function"]["name"] == "get_time"

    # A call whose grant covers nothing is offered nothing: the request it makes
    # carries no tools at all.
    {quiet, _pid} = start_call(tools: [granted: []], llm: [notify: self()])
    Call.text(quiet, "what time is it?")
    assert_receive {:fake_llm, {:request, _messages, _task}}, 2_000
    refute_receive {:fake_llm, {:tools, _tools}}, 300
  end

  # VOICE-8, VOICE-15: the tools that change a call's voice and that say what it
  # may speak with are the build's, and they are offered because the grant covers
  # HEAR-10, HEAR-17: what the build's own grant covers — a call may be pointed at
  # another recogniser, and may read what it could be pointed at — and a call
  # granted the clock alone is offered neither, since neither is part of it.
  test "the hearing's tools are offered by the grant that covers them (HEAR-10, HEAR-17)" do
    offered = Tools.offered(Tools.settings()) |> Enum.map(& &1["function"]["name"])

    assert "choose_hearing" in offered
    assert "list_hearings" in offered

    clock_only =
      Tools.offered(Tools.settings(granted: ["clock:read"])) |> Enum.map(& &1["function"]["name"])

    refute "choose_hearing" in clock_only
    refute "list_hearings" in clock_only
  end

  # them — so a call whose grant covers the clock alone is offered neither, and a
  # model that asks for one anyway is answered as unavailable.
  test "the voice's tools are offered by the grant that covers them, and by no other (VOICE-8, VOICE-15)" do
    offered = Tools.offered(Tools.settings()) |> Enum.map(& &1["function"]["name"])

    assert "choose_voice" in offered
    assert "list_voices" in offered

    clock_only =
      Tools.offered(Tools.settings(granted: ["clock:read"])) |> Enum.map(& &1["function"]["name"])

    refute "choose_voice" in clock_only
    refute "list_voices" in clock_only

    # And a call granted the clock alone answers a request for it as
    # unavailable, without running it (TOOL-3).
    {id, _pid} =
      start_call(
        tools: [granted: ["clock:read"], notify: self()],
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "choose_voice", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["I cannot change my voice."],
          notify: self()
        ]
      )

    Call.text(id, "speak Dutch")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "tool", content: content} = List.last(messages)
    assert content =~ "not available"
  end

  test "a tool that was not offered is answered as unavailable, and is never run (TOOL-3)" do
    {id, _pid} =
      start_call(
        tools: [granted: ["clock:read"], tools: [Clock, TestTool], notify: self()],
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["I cannot do that."],
          notify: self()
        ]
      )

    Call.text(id, "look that up")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "tool", content: content} = List.last(messages)
    assert content =~ "not available"

    # The tool was not run — it would have said so — and the turn ended with the
    # model's reply rather than waiting for a result that could not come.
    refute_received {:tool_run, _run}
    assert_receive {:voice, {:log, %{kind: "clause", text: spoken}}}, 2_000
    assert spoken =~ "I cannot do that."
    assert_receive {:voice, {:timing, _ms}}, 5_000
    assert Call.state(id) == :listening
  end

  test "a tool that runs past its deadline is answered as a timeout (TOOL-5)" do
    {id, _pid} =
      start_call(
        tools: [
          granted: ["test:tool"],
          tools: [TestTool],
          tool_timeout_ms: 100,
          notify: self(),
          never: true
        ],
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          then_deltas: ["I could not look that up."],
          notify: self()
        ]
      )

    Call.text(id, "look that up")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000

    # The tool ran, and the deadline stopped it instead of the turn waiting for
    # it: nothing on the reply's path blocks on a tool.
    assert_receive {:tool_run, %{pid: tool_pid}}, 2_000
    ref = Process.monitor(tool_pid)
    assert_receive {:DOWN, ^ref, :process, ^tool_pid, :killed}, 2_000

    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "tool", content: content} = List.last(messages)
    assert content =~ "test_tool timed out after"

    # The call logs what it asked for and what the model was given of it
    # (LOG-1).
    assert_receive {:voice, {:log, %{kind: "tool", text: "call test_tool"}}}, 2_000
    assert_receive {:voice, {:log, %{kind: "tool", text: result}}}, 2_000
    assert result =~ "result test_tool"
    assert result =~ "timed out"
  end

  test "a result over the output limit is truncated, and says so (TOOL-8)" do
    long = String.duplicate("a", 200)

    {id, _pid} =
      start_call(
        tools: [
          granted: ["test:tool"],
          tools: [TestTool],
          tool_output_limit: 20,
          reply: long,
          notify: self()
        ],
        llm: [
          deltas: [],
          tool_call: %{id: "call_1", name: "test_tool", arguments: "{}"},
          stop_reason: :tool_calls,
          notify: self()
        ]
      )

    Call.text(id, "look that up")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000
    assert %{role: "tool", content: content} = List.last(messages)

    assert String.starts_with?(content, String.duplicate("a", 20))
    assert content =~ "truncated: 200 characters, the first 20 shown"
    refute content =~ long
  end

  test "a result that fits is given whole (TOOL-8)" do
    assert Pipeline.tool_output("short", 20) == "short"
    assert Pipeline.tool_output(String.duplicate("a", 20), 20) == String.duplicate("a", 20)

    cut = Pipeline.tool_output(String.duplicate("a", 21), 20)
    assert String.starts_with?(cut, String.duplicate("a", 20))
    assert cut =~ "[truncated: 21 characters, the first 20 shown]"
  end

  test "the offer is fixed when the call starts: a grant changed during the call takes effect at the next one (TOOL-2)" do
    put_tools(granted: ["clock:read"])

    llm = [
      deltas: [],
      tool_call: %{id: "call_1", name: "get_time", arguments: "{}"},
      stop_reason: :tool_calls,
      then_deltas: ["It is noon."],
      notify: self()
    ]

    {id, _pid} = start_call(llm: llm)
    # The user takes the grant back while this call is running.
    put_tools(granted: [])

    Call.text(id, "what time is it?")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, messages, _task}}, 2_000

    # The clock was offered when the call started, so it is still this call's to
    # run: the model is given the time.
    assert %{role: "tool", content: content} = List.last(messages)
    assert content =~ "It is"

    # A call that starts after the change is offered nothing, and the same tool
    # call is answered as unavailable.
    {second_id, _pid} = start_call(llm: llm)
    Call.text(second_id, "what time is it?")

    assert_receive {:fake_llm, {:request, _first, _task}}, 2_000
    assert_receive {:fake_llm, {:request, later, _task}}, 2_000
    assert %{role: "tool", content: later_content} = List.last(later)
    assert later_content =~ "not available"
  end

  # A call of its own, whose every stage is the tests' fake (HARNESS-5): what a
  # stage answers is its settings, so nothing here reaches a vendor and no test
  # needs a key.
  defp start_call(opts) do
    id = "tools-#{System.unique_integer([:positive])}"
    {:ok, _pid} = call(id, opts)
    on_exit(fn -> Call.close(id) end)
    {id, self()}
  end

  defp call(id, opts) do
    stages = [
      stt: Keyword.merge(FakeSTT.defaults(), Keyword.get(opts, :stt, [])),
      llm: Keyword.merge(FakeLLM.defaults(), Keyword.get(opts, :llm, [])),
      tts: Keyword.merge(FakeTTS.defaults(), Keyword.get(opts, :tts, []))
    ]

    Call.start(id, self(), Keyword.merge(opts, stages))
  end

  # The grant the calls of one test start with (TOOL-2): what a call is
  # configured with is what it offers for the whole of it.
  defp put_tools(settings), do: Application.put_env(:voice_assistant, :tools, settings)
end
