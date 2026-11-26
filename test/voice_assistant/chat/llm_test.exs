defmodule VoiceAssistant.Chat.LLMTest do
  # The model stage itself, with a provider the tests drive (PROV-2, PROV-4):
  # what is opened with which context, what is read out of it, and what closing
  # and stopping it do. The vendor's own request and payload are the provider's
  # tests (PROV-8).
  use ExUnit.Case, async: true

  alias VoiceAssistant.Chat.LLM
  alias VoiceAssistant.FakeLLM

  @messages [
    %{"role" => "system", "content" => "be brief"},
    %{"role" => "user", "content" => "what is the time?"}
  ]

  test "a stage is opened with the turn's context and streams the reply in pieces (PROV-2, PROV-4)" do
    tag = make_ref()

    stream = open(tag, deltas: ["the time", " is noon"])

    assert_receive {^tag, {:delta, "the time"}}, 500
    assert_receive {^tag, {:delta, " is noon"}}, 500
    assert_receive {^tag, {:done, :stop}}, 500
    assert LLM.close(stream) == :ok
  end

  test "the context it is given is the turn's messages, unchanged (PROV-4, PIPE-9)" do
    tag = make_ref()
    messages = @messages

    open(tag, notify: self())

    assert_receive {:fake_llm, {:request, ^messages, _task}}, 500
  end

  test "a tool call arrives as the model's own JSON string (PROV-4)" do
    tag = make_ref()
    call = %{id: "call_1", name: "get_time", arguments: ~s({"zone":"UTC"})}

    open(tag, deltas: ["Let me look. "], tool_call: call, stop_reason: :tool_calls)

    assert_receive {^tag, {:delta, "Let me look. "}}, 500
    assert_receive {^tag, {:tool_call, ^call}}, 500
    assert_receive {^tag, {:done, :tool_calls}}, 500
  end

  test "closing a stage ends the stream, and nothing follows it (PROV-2)" do
    tag = make_ref()
    stream = open(tag, deltas: ["one"], never: true)

    assert_receive {^tag, {:delta, "one"}}, 500

    ref = Process.monitor(stream)

    assert LLM.close(stream) == :ok
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, _event}, 100
  end

  test "stopping a stage abandons the request rather than waiting for it (PROV-2)" do
    tag = make_ref()
    stream = open(tag, deltas: ["one"], never: true, notify: self())

    assert_receive {^tag, {:delta, "one"}}, 500
    assert_receive {:fake_llm, {:request, _messages, task}}, 500

    task_ref = Process.monitor(task)
    ref = Process.monitor(stream)

    assert LLM.stop(stream) == :ok

    assert_receive {:DOWN, ^task_ref, :process, ^task, :killed}, 500
    assert_receive {:DOWN, ^ref, :process, ^stream, :normal}, 500
    refute_receive {^tag, _event}, 100
  end

  test "a provider's failure arrives as an event and never as a crash (PROV-9)" do
    tag = make_ref()

    open(tag, error: :boom)

    assert_receive {^tag, {:error, {:llm, :boom}}}, 500
  end

  test "a provider that raises is an error event, not a crash (PROV-9)" do
    tag = make_ref()

    open(tag, raise: "the vendor exploded")

    assert_receive {^tag, {:error, {:llm, message}}}, 500
    assert message =~ "the vendor exploded"
  end

  test "a request that never answers fails the stage rather than hanging it (PROV-9)" do
    tag = make_ref()

    open(tag, never: true, timeout_ms: 50)

    assert_receive {^tag, {:error, {:llm, :timeout}}}, 500
  end

  defp open(tag, settings) do
    settings = Keyword.merge(FakeLLM.defaults(), settings)

    {:ok, stream} = LLM.open(FakeLLM, self(), tag, @messages, settings)
    on_exit(fn -> LLM.stop(stream) end)
    stream
  end
end
