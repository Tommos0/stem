defmodule VoiceAssistant.PipelineTest do
  use ExUnit.Case, async: true

  alias VoiceAssistant.Pipeline

  # PIPE-4: a clause is a sentence, and a sentence that is not finished yet is
  # held back rather than guessed at.
  test "a reply is cut into clauses at its sentence ends (PIPE-4)" do
    assert Pipeline.clauses("", "Hello there. How are you?") ==
             {["Hello there.", "How are you?"], ""}

    assert Pipeline.clauses("", "Hello there. How") == {["Hello there."], " How"}
  end

  test "a period that is not a sentence end is not one (PIPE-4)" do
    assert Pipeline.clauses("", "The answer is 3.14 exactly.") ==
             {[], "The answer is 3.14 exactly."}

    assert Pipeline.clauses("", "Dr. Smith arrived. He was happy.") ==
             {["Dr. Smith arrived."], " He was happy."}
  end

  # PIPE-4: a sentence past the configured length is cut at its last comma, and
  # a clause is never cut in the middle of a word.
  test "a long sentence is cut at its last comma, and never mid-word (PIPE-4)" do
    assert Pipeline.clauses("", "This is a very long sentence, it goes on and on.", 40) ==
             {["This is a very long sentence,"], " it goes on and on."}

    assert Pipeline.clauses("", "One two three four five six seven eight nine ten.", 40) ==
             {["One two three four five six seven eight"], " nine ten."}
  end

  # PIPE-4: a delta that completes nothing holds everything back, a word with no
  # boundary in it is held whole rather than split, and the same input twice
  # gives the same answer — the cutting is a function of what it is given.
  test "nothing complete is held back, and a word is never split (PIPE-4)" do
    assert Pipeline.clauses("", "and then") == {[], "and then"}
    assert Pipeline.clauses("", "") == {[], ""}

    long_word = String.duplicate("a", 60)
    assert Pipeline.clauses("", long_word <> " rest.", 40) == {[], long_word <> " rest."}

    text = "Hello there. How are you?"
    assert Pipeline.clauses("", text) == Pipeline.clauses("", text)
  end

  # PIPE-4: what has been cut and spoken is not cut again, so the pipeline can
  # hand the whole reply with each delta and get only what is new.
  test "text already spoken is not cut again (PIPE-4)" do
    assert {["One.", "Two."], " Three."} = Pipeline.clauses("", "One. Two. Three.")

    assert {["Three.", "Four!"], ""} =
             Pipeline.clauses("One. Two.", "One. Two. Three. Four!")
  end

  # PIPE-9: the turn's request carries what the assistant is told it is, the
  # turn's final transcript and the results of the tools the model asked for,
  # and never a partial.
  test "a turn's request is the system prompt, the transcript and what a tool answered (PIPE-9)" do
    assert [%{role: "system", content: system}, %{role: "user", content: "hello"}] =
             Pipeline.messages("hello")

    assert system =~ "voice assistant"

    assert [%{role: "system", content: "be brief"}, %{role: "user", content: "hello"}] =
             Pipeline.messages("hello", system_prompt: "be brief")

    # The results of the tools the model asked for are in the request too, after
    # the call the model made and before anything else it is asked.
    with_tool =
      "hello"
      |> Pipeline.messages()
      |> Pipeline.tool_result(%{id: "call_1", name: "get_time", arguments: "{}"}, "It is noon.")

    assert Enum.map(with_tool, & &1.role) == ["system", "user", "assistant", "tool"]
    assert List.last(with_tool).content == "It is noon."
  end

  # PIPE-9: what a tool answered is a message of its own, after the call the
  # model asked for, in the shape a vendor's request carries it in.
  test "a tool's result follows the call the model asked for (PIPE-9)" do
    messages = Pipeline.messages("hello")
    call = %{id: "call_1", name: "get_time", arguments: "{}"}

    assert [%{role: "system"}, %{role: "user"}, assistant, tool] =
             Pipeline.tool_result(messages, call, "12:00")

    assert assistant.role == "assistant"

    assert [%{id: "call_1", type: "function", function: %{name: "get_time"}}] =
             assistant.tool_calls

    assert tool == %{role: "tool", tool_call_id: "call_1", content: "12:00"}
  end

  # LAT-4: a stage over its own configured budget is a violation naming the
  # stage, the utterance and the measured value; one under it is not.
  test "a stage over its own budget is a violation (LAT-4)" do
    assert Pipeline.violation(:llm, 3, 900, llm_budget_ms: 800) ==
             {:over, "llm over budget: 900 ms for utterance 3, budget 800 ms"}

    assert {:over, text} = Pipeline.violation(:tts, 1, 12, tts_budget_ms: 10)
    assert text =~ "tts over budget: 12 ms for utterance 1"

    assert Pipeline.violation(:llm, 3, 800, llm_budget_ms: 800) == :ok
    assert Pipeline.violation(:stt, 1, 4_000, stt_budget_ms: 800) |> elem(0) == :over
  end

  # LAT-4: a stage with no budget configured is not a stage over one, so the
  # spec's numbers are the user's to set rather than the harness's to invent.
  test "a stage with no budget is not over one (LAT-4)" do
    assert Pipeline.violation(:llm, 1, 60_000, []) == :ok
    assert Pipeline.violation(:llm, 1, 60_000, llm_budget_ms: nil) == :ok
  end
end
