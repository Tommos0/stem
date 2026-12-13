defmodule VoiceAssistant.Pipeline do
  @moduledoc """
  The reply's shape: the clauses a reply is cut into, the request a turn's
  model call carries, and the check that a stage stayed inside its own budget
  (PIPE-4, PIPE-9, LAT-4).

  None of it is a process, so all of it is a function of its arguments and can
  be tested on its own: the utterance drives it, the call logs what it says.
  """

  @default_max_chars 80

  @default_min_chars 16

  @default_system_prompt "You are a voice assistant: everything you say is spoken aloud. Answer in one " <>
                           "or two short sentences of plain spoken language, and leave out what can " <>
                           "only be read: no file paths, no code, no commands, no URLs, no hashes or " <>
                           "other long identifiers. Name a thing in words instead."

  @default_stage_failed_text "Sorry, something went wrong. Please say that again."

  # A period that ends one of these, or that follows a single letter, is not the
  # end of a sentence.
  @abbreviations ~w(mr. mrs. ms. dr. prof. sr. jr. st. vs. etc. e.g. i.e. a.m. p.m. inc. ltd. co. approx. dept. est. govt.)

  @closers ~c"\"'”’)]}"

  @doc """
  Cuts the clauses of a reply that are complete, given what has been cut so far.

  `text_so_far` is the reply as the model has written it — every delta so far —
  and `spoken_so_far` is the text already cut into clauses: `text_so_far`
  without the tail the previous call held back. The answer is the clauses now
  complete and the tail held back, so a caller that keeps the tail needs
  nothing else to ask again with the next delta.

  A clause is cut at a sentence end while the text is inside
  `:clause_max_chars`, and one that has run past that length is cut at its last
  comma inside it, or at its last word boundary when it has no comma (PIPE-4,
  PIPE-10). A partial answer is held back rather than guessed at, so a clause is
  never cut in the middle of a word, and a clause is all of the text it was cut
  from but for the space around it — nothing is spoken that is not in the text.
  """
  @spec clauses(String.t(), String.t()) :: {[String.t()], String.t()}
  def clauses(spoken_so_far, text_so_far), do: clauses(spoken_so_far, text_so_far, max_chars())

  @doc """
  `clauses/2` with a clause length of its own, for a caller that would rather
  not read the configuration.
  """
  @spec clauses(String.t(), String.t(), pos_integer()) :: {[String.t()], String.t()}
  def clauses(spoken_so_far, text_so_far, max_chars)
      when is_binary(spoken_so_far) and is_binary(text_so_far) and is_integer(max_chars) do
    spoken_so_far |> pending(text_so_far) |> cut([], max(max_chars, 1))
  end

  @doc """
  The messages of one turn's model request: what the assistant is, the turns the
  session said before this one, and this turn's transcript as the user's message
  (PIPE-9, SESS-10, CONV-7).

  A partial hypothesis is never in it: the request goes out when the turn's final
  transcript is in hand. `settings` are the call's voice settings, which may
  carry a `:system_prompt` of their own. `opts` carries `:history` — the turns
  before this one, as `history/1` reads them out of a transcript — and only the
  last `:context_limit_turns` of it reaches the request: what falls out of the
  window is the system message's digest rather than a silence (CONV-5).

  `:results` are the background results the call hands this turn (ASYNC-7):
  each is a message of its own, in the order they arrived, between what the
  session said before and this turn's transcript — which is where they stand in
  the transcript once the turn is over, so the next request is asked with the
  same context this one was.
  """
  @spec messages(String.t(), keyword(), keyword()) :: [map()]
  def messages(transcript, settings \\ [], opts \\ []) do
    {history, digest} = trim(Keyword.get(opts, :history, []), limit(settings))
    results = Enum.map(Keyword.get(opts, :results, []), &%{role: "user", content: &1})

    [%{role: "system", content: system(digest, settings)}] ++
      history ++ results ++ [%{role: "user", content: transcript}]
  end

  @doc """
  What the model is told when it called an asynchronous tool (ASYNC-2): the
  task has started, and its result comes later — never the result itself.
  """
  @spec task_started(map()) :: String.t()
  def task_started(call) do
    "#{call.name} has started in the background. Its result is not in yet: it " <>
      "is reported when it arrives. Tell the user briefly that it is under way."
  end

  @doc """
  The text a background result is presented with (ASYNC-4, ASYNC-14): which
  task — the tool and the arguments the model started it with — and what came
  of it, as the model is handed it and as the transcript keeps it (ASYNC-5).
  """
  @spec task_result(String.t(), String.t() | nil, :answered | :failed | :timed_out, term()) ::
          String.t()
  def task_result(name, arguments, outcome, detail) do
    task = "The background task #{name}#{task_arguments(arguments)}"

    case outcome do
      :answered -> "#{task} answered: #{detail}"
      :failed -> "#{task} failed: #{inspect(detail)}"
      :timed_out -> "#{task} timed out after #{detail} ms and was stopped."
    end
  end

  @doc """
  The transcript of a turn that presents several pending things at once
  (ORC-5): the text each is presented with (ASYNC-7, MON-15), in the order they
  became pending, a paragraph each. A turn of one is that one's text.
  """
  @spec presented([String.t()]) :: String.t()
  def presented(texts), do: Enum.join(texts, "\n\n")

  defp task_arguments(arguments) when arguments in [nil, "", "{}"], do: ""
  defp task_arguments(arguments) when is_binary(arguments), do: " with #{arguments}"
  defp task_arguments(arguments), do: " with #{inspect(arguments)}"

  @doc """
  The turns a session's transcript holds, as the messages they were said in
  (CONV-4, CONV-7, SESS-10): the user's transcripts, the clauses a reply was cut
  into, and the tool calls and results between them.

  A partial hypothesis is never in it — it is a guess that was replaced — and a
  tool round with no result is left out rather than half said, so a turn the
  transcript caught mid-tool never reaches a vendor as a call with no answer.
  """
  @spec history([map()]) :: [map()]
  def history(lines) do
    lines |> turns() |> Enum.flat_map(&turn_messages/1)
  end

  @doc """
  The messages after a tool answered: the call the model asked for and the
  result it got (PIPE-9), in the shape every vendor's request carries them in.

  This is the seam the turn's tool loop opens — the model's stream names the
  call it wants, the tool runs, and the turn's next request goes out with these
  two messages appended — so the loop and this module stay out of each other's
  way.
  """
  @spec tool_result([map()], map(), String.t()) :: [map()]
  def tool_result(messages, call, result) do
    messages ++
      [
        %{role: "assistant", content: nil, tool_calls: [tool_call(call)]},
        %{role: "tool", tool_call_id: call.id, content: result}
      ]
  end

  defp tool_call(%{id: id, name: name, arguments: arguments}) do
    %{id: id, type: "function", function: %{name: name, arguments: arguments}}
  end

  @doc """
  The line a stage over its own budget is logged as, or `:ok` (LAT-4).

  `settings` are the voice settings the call runs with — a stage with no budget
  configured is a stage that cannot be over one, and the specs name a number
  for none of the three.
  """
  @spec violation(atom(), non_neg_integer(), non_neg_integer(), keyword()) ::
          {:over, String.t()} | :ok
  def violation(stage, turn, ms, settings) do
    case Keyword.get(settings, budget_key(stage)) do
      budget when is_integer(budget) and ms > budget ->
        {:over, "#{stage} over budget: #{ms} ms for utterance #{turn}, budget #{budget} ms"}

      _ ->
        :ok
    end
  end

  defp budget_key(:stt), do: :stt_budget_ms
  defp budget_key(:llm), do: :llm_budget_ms
  defp budget_key(:tts), do: :tts_budget_ms
  defp budget_key(stage), do: :"#{stage}_budget_ms"

  @doc """
  The length a clause is cut at: the call's own setting when it has one, and
  the configured default otherwise.
  """
  @spec clause_max_chars(keyword()) :: pos_integer()
  def clause_max_chars(settings) do
    case Keyword.get(settings, :clause_max_chars) do
      max when is_integer(max) and max > 0 -> max
      _ -> max_chars()
    end
  end

  @doc "What the assistant is told it is, from the call's voice settings."
  @spec system_prompt(keyword()) :: String.t()
  def system_prompt(settings) do
    settings
    |> Keyword.get(:system_prompt, @default_system_prompt)
    |> text(@default_system_prompt)
  end

  @default_tool_timeout_text "That took too long to look up, sorry."

  @doc """
  A tool's result as the model is given it: no longer than the limit, and saying
  so when it was cut (TOOL-8).

  What is cut is cut from the end, and the model is told how much there was and
  how much of it it is being given — a model that needs the rest can ask for
  less of it rather than guess at what is missing.
  """
  @spec tool_output(String.t(), pos_integer()) :: String.t()
  def tool_output(text, limit) when is_binary(text) and is_integer(limit) and limit > 0 do
    length = String.length(text)

    if length > limit do
      String.slice(text, 0, limit) <>
        " … [truncated: #{length} characters, the first #{limit} shown]"
    else
      text
    end
  end

  @doc """
  What the model is told when a tool ran past its deadline (TOOL-5): which call
  did not answer, and how long it was given.

  A tool's result is the model's whole view of what happened, so a tool that did
  not answer is a result too — one the model can go on from.
  """
  @spec tool_timeout(map(), non_neg_integer()) :: String.t()
  def tool_timeout(call, ms), do: "#{call.name} timed out after #{ms} ms."

  @doc """
  What the model is told when it asked for a tool the call does not offer
  (TOOL-3): the tool was not run, and the answer says so.
  """
  @spec tool_unavailable(String.t()) :: String.t()
  def tool_unavailable(name), do: "#{name} is not available on this call."

  @doc """
  What the model is told when a tool failed.

  No requirement names this one: TOOL-3 and TOOL-5 say what the model is told
  about a tool that was not offered and one that ran too long, and a tool that
  answers with an error is the third way a call has nothing to give it. It is
  answered like the others, because a result is what the model needs to go on.
  """
  @spec tool_failed(String.t(), term()) :: String.t()
  def tool_failed(name, reason), do: "#{name} failed: #{inspect(reason)}"

  @doc "What the assistant says out loud when a tool ran past its deadline (TOOL-5)."
  @spec tool_timeout_text(keyword()) :: String.t()
  def tool_timeout_text(settings) do
    settings
    |> Keyword.get(:tool_timeout_text, @default_tool_timeout_text)
    |> text(@default_tool_timeout_text)
  end

  @doc "What the assistant says when a stage failed (PIPE-7)."
  @spec stage_failed_text(keyword()) :: String.t()
  def stage_failed_text(settings) do
    settings
    |> Keyword.get(:stage_failed_text, @default_stage_failed_text)
    |> text(@default_stage_failed_text)
  end

  defp text(value, _default) when is_binary(value), do: value
  defp text(_value, default), do: default

  ## cutting a reply into clauses

  # The text not yet cut into clauses: everything the model has written past
  # what has already been spoken.
  defp pending(spoken_so_far, text_so_far) do
    rest = String.replace_prefix(text_so_far, spoken_so_far, "")

    if rest == text_so_far and spoken_so_far != "",
      do: text_so_far,
      else: rest
  end

  defp cut("", acc, _max), do: {Enum.reverse(acc), ""}

  defp cut(pending, acc, max) do
    case next_clause(pending, max) do
      {:clause, clause, rest} -> cut(rest, [clause | acc], max)
      :hold -> {Enum.reverse(acc), pending}
    end
  end

  defp next_clause(pending, max) do
    case break_at(pending, max) do
      :hold ->
        :hold

      {at, length} ->
        clause = pending |> binary_part(0, at + length) |> String.trim()

        if clause == "" do
          :hold
        else
          {:clause, clause, binary_part(pending, at + length, byte_size(pending) - at - length)}
        end
    end
  end

  # Where the pending text ends its first clause, as an offset and a length
  # past it, or `:hold` while there is nothing to cut without guessing.
  defp break_at(pending, max) do
    case sentence_end(pending) do
      {:cut, at, length} when at + length <= max -> {at, length}
      _ -> long_break(pending, max)
    end
  end

  # A sentence that has run past the configured length is cut at its last
  # comma, or failing that at its last word boundary (PIPE-4). A word with no
  # boundary in it at all is held back whole.
  defp long_break(pending, max) do
    if String.length(pending) > max do
      window = String.slice(pending, 0, max)

      case comma_at(window) do
        nil ->
          case last_of(window, " ") do
            nil -> :hold
            at -> {at, 0}
          end

        at ->
          {at, 1}
      end
    else
      :hold
    end
  end

  # The last comma inside the window, unless the clause it would end is shorter
  # than `:clause_min_chars` (PIPE-10). A reply that opens with "Ja," is then
  # spoken as one clause rather than as an interjection with a sentence end
  # after it, and the cut falls at the word boundary behind the length instead.
  defp comma_at(window) do
    case last_of(window, ",") do
      nil ->
        nil

      at ->
        clause = window |> binary_part(0, at) |> String.trim()
        if String.length(clause) >= min_chars(), do: at
    end
  end

  defp last_of(window, separator) do
    case :binary.matches(window, separator) do
      [] -> nil
      matches -> matches |> List.last() |> elem(0)
    end
  end

  # The first complete sentence end in the text: where it is, and how much of
  # the text belongs to it (the terminator and any closing quote or bracket).
  defp sentence_end(text), do: find_end(text, 0)

  defp find_end(text, from) do
    case :binary.match(text, [".", "!", "?"], scope: {from, byte_size(text) - from}) do
      :nomatch ->
        :none

      {at, length} ->
        case classify(text, at, length) do
          {:cut, _at, _length} = cut -> cut
          :held -> :held
          :no -> find_end(text, at + length)
        end
    end
  end

  defp classify(text, at, length) do
    cond do
      binary_part(text, at, length) != "." -> complete(text, at, length)
      mid_number?(text, at) -> :no
      abbreviation?(text, at) -> :no
      # A period at the very end of the text may be a decimal point or the end
      # of a number still being written: the next delta says which.
      at + length == byte_size(text) -> :held
      true -> complete(text, at, length)
    end
  end

  defp complete(text, at, length) do
    {at, length} = include_closers(text, at, length)

    case byte_at(text, at + length) do
      nil -> {:cut, at, length}
      byte when byte in [?\s, ?\t, ?\n, ?\r] -> {:cut, at, length}
      _ -> :no
    end
  end

  defp include_closers(text, at, length) do
    case byte_at(text, at + length) do
      byte when byte in @closers -> include_closers(text, at, length + 1)
      _ -> {at, length}
    end
  end

  # A period inside a number: `3.14` is one number, not two clauses.
  defp mid_number?(text, at) do
    digit?(byte_at(text, at - 1)) and digit?(byte_at(text, at + 1))
  end

  defp digit?(byte) when byte in ?0..?9, do: true
  defp digit?(_byte), do: false

  # The word the period ends, with the period: `Dr.` and `e.g.` are not
  # sentences, and neither is an initial like `J.`.
  defp abbreviation?(text, at) do
    token = token_before(text, at)
    token in @abbreviations or Regex.match?(~r/^\p{L}\.$/u, token)
  end

  defp token_before(text, at) do
    case Regex.run(~r/(\S*)$/u, binary_part(text, 0, at)) do
      [_, token] -> String.downcase(token) <> "."
      _ -> "."
    end
  end

  defp byte_at(_text, at) when at < 0, do: nil

  defp byte_at(text, at) do
    case text do
      <<_::binary-size(at), byte, _::binary>> -> byte
      _ -> nil
    end
  end

  # The shortest clause a comma may end (PIPE-10): shorter than this, a comma is
  # not a boundary and the cut falls at a word boundary instead.
  defp min_chars do
    case Application.get_env(:voice_assistant, :voice, []) do
      settings when is_list(settings) ->
        case Keyword.get(settings, :clause_min_chars) do
          min when is_integer(min) and min >= 0 -> min
          _ -> @default_min_chars
        end

      _ ->
        @default_min_chars
    end
  end

  defp max_chars do
    case Application.get_env(:voice_assistant, :voice, []) do
      settings when is_list(settings) ->
        case Keyword.get(settings, :clause_max_chars) do
          max when is_integer(max) and max > 0 -> max
          _ -> @default_max_chars
        end

      _ ->
        @default_max_chars
    end
  end

  ## the context a request is asked with (CONV-4, CONV-5, CONV-7)

  # A turn is a final transcript and what the reply made of it: the lines
  # between one final and the next (CONV-4).
  #
  # A background result is a final too (CONV-12), but not one that starts a
  # turn: it arrived while a turn was going on, or between two, and it is kept
  # where it arrived — in the turn it fell in, or as the first line of a turn of
  # its own when there is none (ASYNC-5, ASYNC-7).
  defp turns(lines) do
    {turns, current} =
      Enum.reduce(lines, {[], []}, fn
        %{"kind" => "final", "input" => "task"} = line, {turns, current} ->
          {turns, [line | current]}

        %{"kind" => "final"} = line, {turns, current} ->
          {flush_turn(turns, current), [line]}

        _line, {turns, []} ->
          {turns, []}

        line, {turns, current} ->
          {turns, [line | current]}
      end)

    Enum.reverse(flush_turn(turns, current))
  end

  defp flush_turn(turns, []), do: turns
  defp flush_turn(turns, current), do: [Enum.reverse(current) | turns]

  defp turn_messages(lines) do
    {messages, buffer, _held} =
      Enum.reduce(lines, {[], "", nil}, fn
        # A background result is what the model was handed, where it was handed
        # it: after what the reply had said so far (ASYNC-7).
        %{"kind" => "final", "input" => "task", "transcript" => transcript},
        {messages, buffer, held}
        when is_binary(transcript) ->
          {messages ++ said(buffer) ++ [%{role: "user", content: transcript}], "", held}

        %{"kind" => "final", "transcript" => transcript}, {messages, "", held}
        when is_binary(transcript) ->
          {messages ++ [%{role: "user", content: transcript}], "", held}

        %{"kind" => "reply", "text" => text}, {messages, buffer, held} when is_binary(text) ->
          {messages, join(buffer, text), held}

        %{"kind" => "tool_call"} = line, {messages, buffer, nil} ->
          {messages ++ said(buffer), "", line}

        %{"kind" => "tool_result"} = line, {messages, buffer, %{"id" => id} = call} ->
          if line["id"] == id do
            messages = messages ++ said(buffer)

            {messages ++ [tool_call_message(call), tool_result_message(line)], "", nil}
          else
            {messages, buffer, call}
          end

        _line, acc ->
          acc
      end)

    messages ++ said(buffer)
  end

  defp said(""), do: []
  defp said(text), do: [%{role: "assistant", content: text}]

  defp tool_call_message(%{"id" => id, "name" => name} = call) do
    arguments = Map.get(call, "arguments") || "{}"

    %{
      role: "assistant",
      content: nil,
      tool_calls: [tool_call(%{id: id, name: name, arguments: arguments})]
    }
  end

  defp tool_result_message(%{"id" => id} = line) do
    %{role: "tool", tool_call_id: id, content: Map.get(line, "result") || ""}
  end

  defp join("", text), do: text
  defp join(said, text), do: said <> " " <> text

  # CONV-5: how many turns of a session's transcript a request is asked with, and
  # what a request does with the ones that no longer fit.
  @default_context_limit_turns 20

  defp trim(history, nil), do: {history, nil}

  defp trim(history, limit) do
    drop = max(Enum.count(history, &(&1.role == "user")) - limit, 0)

    if drop == 0 do
      {history, nil}
    else
      {dropped, kept} = split_at_turn(history, drop)
      {kept, digest(dropped)}
    end
  end

  # The history from the turn after the `drop`-th: a turn begins with the user's
  # message, so what is kept begins with one, and an assistant's message or a
  # tool's never starts a context on its own.
  defp split_at_turn(history, drop) do
    {dropped, kept, _seen} =
      Enum.reduce(history, {[], [], 0}, fn
        %{role: "user"} = message, {dropped, [], seen} when seen < drop ->
          {[message | dropped], [], seen + 1}

        %{role: "user"} = message, {dropped, kept, seen} ->
          {dropped, [message | kept], seen + 1}

        message, {dropped, [], seen} ->
          {[message | dropped], [], seen}

        message, {dropped, kept, seen} ->
          {dropped, [message | kept], seen}
      end)

    {Enum.reverse(dropped), Enum.reverse(kept)}
  end

  # What fell out of the window, in short: the turns the kept history does not
  # overlap with, which are the oldest ones, cut to a budget of their own.
  @digest_chars 500

  defp digest(dropped) do
    said = dropped |> Enum.filter(&(&1.role == "user")) |> Enum.map_join(" ", & &1.content)

    case one_line(said) do
      "" ->
        nil

      said ->
        cut = String.slice(said, 0, @digest_chars)
        more = if String.length(said) > @digest_chars, do: " ...", else: ""
        turns = Enum.count(dropped, &(&1.role == "user"))

        "Earlier in this conversation (#{turns} turns, in short): #{cut}#{more}"
    end
  end

  defp limit(settings) do
    configured =
      Keyword.get(
        settings,
        :context_limit_turns,
        Application.get_env(:voice_assistant, :context_limit_turns, @default_context_limit_turns)
      )

    case configured do
      limit when is_integer(limit) and limit > 0 -> limit
      _ -> nil
    end
  end

  defp system(nil, settings), do: system_prompt(settings)
  defp system(digest, settings), do: system_prompt(settings) <> "\n\n" <> digest

  defp one_line(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()
end
