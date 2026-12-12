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

  # PIPE-10: a sentence end inside the clause length is the boundary a voice
  # wants, so it is taken even when an earlier comma is inside that length too.
  test "a sentence end inside the clause length beats an earlier comma (PIPE-10)" do
    assert Pipeline.clauses("", "Hello there, friend. And another sentence.", 30) ==
             {["Hello there, friend."], " And another sentence."}
  end

  # PIPE-10: past that length the cut falls at the last comma inside it, or at
  # the last word boundary when there is no comma.
  test "past the clause length the cut falls at a comma, then at a space (PIPE-10)" do
    assert Pipeline.clauses("", "One two three four, five six seven eight.", 30) ==
             {["One two three four,"], " five six seven eight."}

    assert Pipeline.clauses("", "One two three four five six seven eight.", 30) ==
             {["One two three four five six"], " seven eight."}
  end

  # PIPE-10: a comma that would end a clause shorter than `:clause_min_chars` is
  # not a boundary. A reply that opens with "Ja," is then one clause, cut at a
  # word boundary, rather than an interjection followed by a sentence end — and
  # it costs no latency, the clause being shorter than the length either way.
  test "a comma that would end a clause shorter than the minimum is not a boundary (PIPE-10)" do
    reply =
      "Ja, dat klopt helemaal en ik heb dat gisteren ook al tegen je gezegd toen we het over de opname hadden."

    assert {[clause], rest} = Pipeline.clauses("", reply, 80)

    assert clause ==
             "Ja, dat klopt helemaal en ik heb dat gisteren ook al tegen je gezegd toen we"

    assert rest == " het over de opname hadden."

    # At a length where the comma is the only boundary before it, the cut falls
    # at the word boundary behind it rather than after "Nee,".
    assert Pipeline.clauses("", "Nee, dat klopt helemaal niet en dat is jammer genoeg zo.", 30) ==
             {["Nee, dat klopt helemaal niet"], " en dat is jammer genoeg zo."}
  end

  # PIPE-10: `:clause_max_chars` is what a call cuts with, and a sentence of an
  # ordinary length is one clause rather than two pieces — at a 30-character
  # length this sentence was cut at its last space and spoken as "…lokale tijd"
  # followed by "opvragen.".
  test "a sentence of a normal length is one clause at the configured length (PIPE-10)" do
    sentence = "Ik kan de huidige lokale tijd opvragen."

    assert Pipeline.clause_max_chars([]) == 80
    assert Pipeline.clauses("", sentence) == {[], sentence}
    assert Pipeline.clauses("", sentence <> " En nog iets.") == {[sentence], " En nog iets."}
  end

  # PIPE-4, PIPE-10: a sentence past the configured length is cut at its last
  # comma, and a clause is never cut in the middle of a word.
  test "a long sentence is cut at its last comma, and never mid-word (PIPE-4, PIPE-10)" do
    assert Pipeline.clauses("", "This is a very long sentence, it goes on and on.", 40) ==
             {["This is a very long sentence,"], " it goes on and on."}

    assert Pipeline.clauses("", "One two three four five six seven eight nine ten.", 40) ==
             {["One two three four five six seven eight"], " nine ten."}
  end

  # PIPE-4, PIPE-10: a delta that completes nothing holds everything back, a word
  # with no boundary in it is held whole rather than split, and the same input twice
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

  # PIPE-12: what the assistant is told it is says the reply is spoken aloud and
  # keeps it to what speech can carry; a prompt of the call's own is what the
  # request carries in its place. The prompt this app ships in `config/config.exs`
  # and the built-in one are the same text, so a call asked with either hears the
  # same instruction, and a deployment that writes its own prompt keeps the two
  # together.
  test "the prompt keeps the reply to what can be spoken (PIPE-12)" do
    prompt = Pipeline.system_prompt(Application.get_env(:voice_assistant, :voice, []))

    assert prompt =~ "spoken aloud"
    assert prompt =~ "short sentences"
    assert prompt =~ "spoken language"

    for readable_only <- ["file path", "code", "command", "URL", "hash", "long identifiers"] do
      assert prompt =~ readable_only
    end

    assert Pipeline.system_prompt([]) == prompt
    assert Pipeline.system_prompt(system_prompt: "be brief") == "be brief"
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

  ## the context a request is asked with (CONV-4, CONV-5, CONV-7)

  alias VoiceAssistant.Session

  defp session_lines do
    [
      Session.line("call-1", 0, "call_start", %{}),
      Session.line("call-1", 1, "final", %{transcript: "how are you"}),
      Session.line("call-1", 2, "partial", %{transcript: "how are"}),
      Session.line("call-1", 3, "reply", %{text: "I am well,"}),
      Session.line("call-1", 4, "reply", %{text: "thank you."}),
      Session.line("call-1", 5, "final", %{transcript: "and you"}),
      Session.line("call-1", 6, "tool_call", %{id: "t1", name: "get_time", arguments: "{}"}),
      Session.line("call-1", 7, "tool_result", %{id: "t1", name: "get_time", result: "noon"})
    ]
  end

  # CONV-4, CONV-7: the context is what a session said — finals, replies and
  # tool rounds — and a partial hypothesis is never in it.
  test "the context is a session's turns, and no partial is in it (CONV-4, CONV-7)" do
    assert Pipeline.history(session_lines()) == [
             %{role: "user", content: "how are you"},
             %{role: "assistant", content: "I am well, thank you."},
             %{role: "user", content: "and you"},
             %{
               role: "assistant",
               content: nil,
               tool_calls: [
                 %{id: "t1", type: "function", function: %{name: "get_time", arguments: "{}"}}
               ]
             },
             %{role: "tool", tool_call_id: "t1", content: "noon"}
           ]
  end

  # CONV-7: a tool round the transcript caught in the middle — the call asked and
  # never got an answer — is left out rather than reaching a vendor as a call
  # with no result.
  test "a tool call with no result is left out (CONV-7)" do
    lines =
      session_lines() ++ [Session.line("call-2", 0, "tool_call", %{id: "t2", name: "clock"})]

    refute Enum.any?(Pipeline.history(lines), fn message ->
             Enum.any?(message[:tool_calls] || [], &(&1.id == "t2"))
           end)
  end

  # SESS-10, CONV-7: the request carries what the session said before this turn,
  # and this turn's transcript after it.
  test "a request carries the session's turns and this one (SESS-10, CONV-7)" do
    messages = Pipeline.messages("this turn", [], history: Pipeline.history(session_lines()))

    assert [%{role: "system"}, %{role: "user", content: "how are you"} | rest] = messages
    assert List.last(rest) == %{role: "user", content: "this turn"}
  end

  # ASYNC-7: the background results a turn is handed stand between what the
  # session said and this turn's transcript, one message each, oldest first.
  test "a turn's request carries the results it was handed in front of its transcript (ASYNC-7)" do
    messages =
      Pipeline.messages("what did you find", [],
        history: Pipeline.history(session_lines()),
        results: ["first result", "second result"]
      )

    assert Enum.take(messages, -3) == [
             %{role: "user", content: "first result"},
             %{role: "user", content: "second result"},
             %{role: "user", content: "what did you find"}
           ]

    # A turn handed nothing is asked as it always was.
    assert Pipeline.messages("x", [], results: []) == Pipeline.messages("x", [])
  end

  # ASYNC-7, CONV-12: a background result read back is what the model was
  # handed, where it was handed it — it does not start a turn and split the
  # reply it arrived in — and finals written before `input` existed read as they
  # always did.
  test "a task final reads back as the result the model was handed (ASYNC-7, CONV-12)" do
    lines = [
      Session.line("call-1", 1, "final", %{transcript: "ask Elia"}),
      Session.line("call-1", 2, "reply", %{text: "On it."}),
      Session.line("call-1", 3, "final", %{
        transcript: "The background task ask_elia answered: done",
        input: "task",
        name: "ask_elia",
        outcome: "answered"
      }),
      Session.line("call-1", 4, "reply", %{text: "Elia is done."}),
      Session.line("call-1", 5, "final", %{transcript: "thanks"})
    ]

    assert Pipeline.history(lines) == [
             %{role: "user", content: "ask Elia"},
             %{role: "assistant", content: "On it."},
             %{role: "user", content: "The background task ask_elia answered: done"},
             %{role: "assistant", content: "Elia is done."},
             %{role: "user", content: "thanks"}
           ]

    # A result first in a transcript is a turn of its own.
    assert [%{role: "user", content: "The background task" <> _} | _] =
             Pipeline.history(Enum.drop(lines, 2))
  end

  # CONV-5: what falls out of the window is the system message's digest rather
  # than a silence.
  test "the context is trimmed oldest-first, and the rest is digested (CONV-5)" do
    history = Pipeline.history(session_lines())
    messages = Pipeline.messages("this turn", [context_limit_turns: 1], history: history)

    assert [%{role: "system", content: system} | rest] = messages

    assert system =~ "Earlier in this conversation"
    assert system =~ "how are you"
    refute system =~ "and you"

    assert rest == [
             %{role: "user", content: "and you"},
             %{
               role: "assistant",
               content: nil,
               tool_calls: [
                 %{id: "t1", type: "function", function: %{name: "get_time", arguments: "{}"}}
               ]
             },
             %{role: "tool", tool_call_id: "t1", content: "noon"},
             %{role: "user", content: "this turn"}
           ]
  end

  test "a context inside its window is left alone (CONV-5)" do
    history = Pipeline.history(session_lines())
    messages = Pipeline.messages("this turn", [context_limit_turns: 2], history: history)

    assert [%{role: "system", content: system} | _rest] = messages
    refute system =~ "Earlier in this conversation"
  end
end

# PIPE-10: the lengths a clause is cut at are configuration, and what the module
# falls back to when it finds none is the same length this machine is configured
# with — a module constant that disagreed with `config/config.exs` would cut at
# a length no one declared, silently and only where the configuration is missing.
# It replaces the configuration to see that, so it is not one of the async tests.
defmodule VoiceAssistant.PipelineDefaultsTest do
  use ExUnit.Case, async: false

  alias VoiceAssistant.Pipeline

  test "the module's fallback clause length is the configured one (PIPE-10)" do
    configured = Application.get_env(:voice_assistant, :voice, [])

    on_exit(fn -> Application.put_env(:voice_assistant, :voice, configured) end)

    reply = "Ja, dat klopt helemaal en ik heb dat gisteren ook al tegen je gezegd."

    Application.put_env(:voice_assistant, :voice, [])
    assert Pipeline.clause_max_chars([]) == 80
    assert Pipeline.clauses("", reply) == Pipeline.clauses("", reply, 80)

    Application.put_env(:voice_assistant, :voice, configured)
    assert Pipeline.clauses("", reply) == Pipeline.clauses("", reply, 80)
  end
end
