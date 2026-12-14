defmodule VoiceAssistant.Conversation do
  @moduledoc """
  A session's conversation as its page reads it back (VIEW-9, VIEW-10).

  What the page shows of a session that is not on a call is what the session
  kept: its transcript's turns (`specs/conversation.md`, CONV) and, under each
  of them, the events of the call that turn was in, read from that call's own
  record (`specs/recording.md`, REC-6). A turn is the final transcript it was
  asked with, the reply it was answered with, and the reasoning the model gave
  for it (CONV-13).

  A call's events are placed in the turn whose final was written at or before
  them: both the transcript's lines and the record's carry the wall-clock time
  their event happened (CONV-8, REC-6), and both are in the order they happened,
  so the two lists are walked together rather than each event searched for.
  What happened before a call's first turn is the call's own block above its
  turns, and what happened from its end onwards is the block below them (VIEW-4).

  A call whose recording is off (REC-14) left no events to read, and its turns
  are shown without them.
  """

  alias VoiceAssistant.{Recording, Session}

  @typedoc """
  One turn of a conversation: what the user said and what answered it, with the
  model's reasoning, the requests the model was asked with while it was the turn,
  and the events of the call then.
  """
  @type turn :: %{
          who: :user,
          text: String.t(),
          input: String.t() | nil,
          at: String.t() | nil,
          reply: String.t(),
          reasoning: String.t(),
          requests: [map()],
          events: [map()]
        }

  @typedoc """
  One block of a call: the events the call emitted, and the requests it made,
  kept apart because the page folds them apart (VIEW-3, VIEW-13, VIEW-17).
  """
  @type block :: %{events: [map()], requests: [map()]}

  @typedoc """
  One call of a session, as the page shows it: the events before its first turn,
  its turns, and the events from its end.
  """
  @type call :: %{
          call: String.t() | nil,
          at: String.t() | nil,
          recorded?: boolean(),
          before: block(),
          turns: [turn()],
          after: block()
        }

  @doc """
  A session's conversation, oldest call first (VIEW-9).
  """
  @spec read(String.t()) :: [call()]
  def read(id) do
    id
    |> Session.read()
    |> Enum.chunk_by(&Map.get(&1, "call"))
    |> Enum.map(fn [first | _] = lines -> call(id, first["call"], lines) end)
  end

  defp call(id, call, lines) do
    turns = turns(lines)

    %{call: call, at: first_at(lines), turns: turns}
    |> Map.merge(events(id, call, turns))
  end

  # VIEW-10: a call whose record is not there — recording off (REC-14), or a
  # record that was never written — is its turns and no events at all.
  defp events(id, call, turns) do
    case record_events(id, call) do
      :none ->
        %{recorded?: false, before: block([]), after: block([])}

      {:ok, events} ->
        {events, end_of_call} = split_at_end(events)
        {before, turns} = place(events, turns)
        %{recorded?: true, before: block(before), after: block(end_of_call), turns: turns}
    end
  end

  ## the turns a call said

  defp turns(lines) do
    lines
    |> Enum.reduce([], &turn/2)
    |> Enum.reverse()
  end

  defp turn(%{"kind" => "final"} = line, turns) do
    [
      %{
        who: :user,
        text: text(line, "transcript"),
        input: Map.get(line, "input"),
        at: Map.get(line, "at"),
        reply: "",
        reasoning: "",
        requests: [],
        events: []
      }
      | turns
    ]
  end

  defp turn(%{"kind" => "reply"} = line, [turn | rest]),
    do: [%{turn | reply: add(turn.reply, text(line, "text"))} | rest]

  defp turn(%{"kind" => "reasoning"} = line, [turn | rest]),
    do: [%{turn | reasoning: add(turn.reasoning, text(line, "text"))} | rest]

  defp turn(_line, turns), do: turns

  defp text(line, key) do
    case Map.get(line, key) do
      text when is_binary(text) -> text
      _none -> ""
    end
  end

  defp add("", text), do: text
  defp add(said, ""), do: said
  defp add(said, text), do: said <> " " <> text

  ## the events of the call, in the turns they happened in

  # VIEW-4: the call's own end is the block below the turns — the line that says
  # the call ended and whatever came after it — and everything before it belongs
  # to a turn or to the call's start.
  defp split_at_end(events) do
    case last_end(events) do
      nil -> {events, []}
      index -> Enum.split(events, index)
    end
  end

  defp last_end(events) do
    events
    |> Enum.with_index()
    |> Enum.filter(fn {event, _index} -> Map.get(event, "kind") == "call_end" end)
    |> List.last()
    |> case do
      nil -> nil
      {_event, index} -> index
    end
  end

  # VIEW-10: an event belongs to the last turn whose final was written at or
  # before it, and to the call when it happened before the first one.
  defp place(events, []), do: {events, []}

  defp place(events, turns) do
    starts = turns |> Enum.map(& &1.at) |> List.to_tuple()
    count = tuple_size(starts)

    {by_turn, before, _index} =
      Enum.reduce(events, {%{}, [], -1}, fn event, {by_turn, before, index} ->
        index = step(starts, count, index, Map.get(event, "at"))

        if index < 0 do
          {by_turn, [event | before], index}
        else
          {Map.update(by_turn, index, [event], &(&1 ++ [event])), before, index}
        end
      end)

    turns =
      turns
      |> Enum.with_index()
      |> Enum.map(fn {turn, index} -> put(Map.get(by_turn, index, []), turn) end)

    {Enum.reverse(before), turns}
  end

  # VIEW-13, VIEW-17: a request the model was asked with is the turn's own block
  # rather than a line of its events block, and a block of the call's is its
  # requests apart the same way (VIEW-3).
  defp put(events, turn) do
    %{turn | requests: requests(events), events: Enum.reject(events, &request?/1)}
  end

  defp block(events) do
    %{events: Enum.reject(events, &request?/1), requests: requests(events)}
  end

  defp requests(events), do: Enum.filter(events, &request?/1)

  defp request?(%{"kind" => "request"}), do: true
  defp request?(_event), do: false

  defp step(_starts, _count, index, nil), do: index

  defp step(starts, count, index, at) when index + 1 < count do
    if at_or_before(elem(starts, index + 1), at),
      do: step(starts, count, index + 1, at),
      else: index
  end

  defp step(_starts, _count, index, _at), do: index

  defp at_or_before(start, at) when is_binary(start) and is_binary(at), do: start <= at
  defp at_or_before(_start, _at), do: false

  ## the call's record

  defp record_events(id, call) do
    path = Path.join(Recording.dir(id, call), "events.ndjson")

    case File.read(path) do
      {:ok, body} ->
        {:ok, body |> String.split("\n", trim: true) |> Enum.flat_map(&decode/1)}

      {:error, _reason} ->
        :none
    end
  end

  defp decode(line) do
    case Jason.decode(line) do
      {:ok, event} when is_map(event) -> [event]
      _other -> []
    end
  end

  defp first_at([first | _]), do: Map.get(first, "at")
  defp first_at([]), do: nil
end
