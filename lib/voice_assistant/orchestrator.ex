defmodule VoiceAssistant.Orchestrator do
  @moduledoc """
  What the call asks its model when it is free and something is pending
  (`specs/orchestrator.md`, ORC): the snapshot the request carries (ORC-3), the
  request's messages (ORC-4), and the reading of the answer into a decision or
  into a malformed one (ORC-9).

  Everything here but `ask/3` is a function of its arguments, as `Pipeline` is:
  the call holds the pending things and the clock, and hands them in. `ask/3` is
  the request itself, run in a process of the call's, never in the call's own —
  so nothing on the user's path waits on it (ORC-11).

  A pending thing, as the call hands it in, is a map of `:id` (the call's own
  name for it, which the decision names it by), `:kind` (`"result"` or
  `"event"`), `:from` (the tool or the watch's source), `:at` (the monotonic
  millisecond it became pending) and `:text` (what it is presented with,
  ASYNC-7, MON-15). The list is oldest first.
  """

  alias VoiceAssistant.Chat.LLM

  # What a request's snapshot message begins with: the model reads the JSON
  # after it, and a fake model tells an orchestrator request from a turn by it
  # (`request?/1`).
  @snapshot_header "Snapshot (JSON):\n"

  @default_prompt """
  You decide what a voice assistant tells its user now. The user is not \
  speaking and the assistant is not speaking. The snapshot lists things that \
  are waiting to be told — results of background tasks and news from a \
  watched chat — with how long each has waited, and what the user and the \
  assistant last said. Choose which of them to tell the user now. Several may \
  be told together when they belong together. Telling nothing yet is a valid \
  answer: what is not told now is told later. Answer with JSON only, of the \
  shape {"present": [ids], "reason": "one short sentence"}, naming only ids \
  from the snapshot.\
  """

  @type item :: %{
          id: String.t(),
          kind: String.t(),
          from: String.t() | nil,
          at: integer(),
          text: String.t()
        }

  @type decision :: %{present: [String.t()], reason: String.t() | nil}

  @doc "The instruction the model is given (`:orchestrator_prompt`, ORC-4)."
  @spec prompt(keyword()) :: String.t()
  def prompt(settings) do
    case Keyword.get(settings, :orchestrator_prompt) do
      text when is_binary(text) and text != "" -> text
      _ -> @default_prompt
    end
  end

  @doc "How long a decision is waited for (`:orchestrator_timeout_ms`, ORC-9)."
  @spec timeout_ms(keyword()) :: pos_integer()
  def timeout_ms(settings), do: positive(settings, :orchestrator_timeout_ms, 4_000)

  @doc "How many pending things a snapshot carries (`:orchestrator_max_items`, ORC-3)."
  @spec max_items(keyword()) :: pos_integer()
  def max_items(settings), do: positive(settings, :orchestrator_max_items, 5)

  @doc "How much of each text a snapshot carries (`:orchestrator_text_chars`, ORC-3)."
  @spec text_chars(keyword()) :: pos_integer()
  def text_chars(settings), do: positive(settings, :orchestrator_text_chars, 400)

  @doc """
  The snapshot a request carries (ORC-3): the oldest pending things, up to
  `:orchestrator_max_items`, each with its id, kind, source, age and text cut
  to `:orchestrator_text_chars`; how many more are pending; how long since the
  user last spoke (`nil` when they have not in this call); and the last user
  turn and last reply, each cut.

  `situation` holds `:now`, `:user_at`, `:last_user` and `:last_reply`.
  """
  @spec snapshot([item()], map(), keyword()) :: map()
  def snapshot(items, situation, settings) do
    max = max_items(settings)
    chars = text_chars(settings)
    now = Map.fetch!(situation, :now)
    {shown, rest} = Enum.split(items, max)

    %{
      pending:
        Enum.map(shown, fn item ->
          %{
            id: item.id,
            kind: item.kind,
            from: item.from,
            pending_ms: max(now - item.at, 0),
            text: cut(item.text, chars)
          }
        end),
      more_pending: length(rest),
      since_user_spoke_ms:
        case situation[:user_at] do
          nil -> nil
          at -> max(now - at, 0)
        end,
      last_user: cut(situation[:last_user], chars),
      last_reply: cut(situation[:last_reply], chars)
    }
  end

  @doc """
  The request's messages (ORC-4): the configured prompt as the system message
  and the snapshot as the one user message. No tools are offered — that is the
  settings `ask/3` is given, not these messages.
  """
  @spec messages(map(), keyword()) :: [map()]
  def messages(snapshot, settings) do
    [
      %{role: "system", content: prompt(settings)},
      %{role: "user", content: @snapshot_header <> Jason.encode!(snapshot)}
    ]
  end

  @doc """
  Whether `messages` are an orchestrator request rather than a turn's: its last
  message is the snapshot.
  """
  @spec request?([map()]) :: boolean()
  def request?(messages) when is_list(messages) do
    case List.last(messages) do
      %{role: "user", content: @snapshot_header <> _} -> true
      _ -> false
    end
  end

  def request?(_messages), do: false

  @doc "The snapshot a request's messages carry, decoded, or `nil`."
  @spec snapshot_of([map()]) :: map() | nil
  def snapshot_of(messages) do
    with true <- request?(messages),
         %{content: @snapshot_header <> json} <- List.last(messages),
         {:ok, snapshot} <- Jason.decode(json) do
      snapshot
    else
      _ -> nil
    end
  end

  @doc """
  The model's answer read as a decision (ORC-4, ORC-9): a JSON object with
  `present`, a list of ids the snapshot held, and `reason`, a string. A fenced
  block or words around the object are tolerated; anything else — no object, no
  list, an id the snapshot did not hold — is malformed, with what was wrong.
  """
  @spec decision(String.t(), map()) :: {:ok, decision()} | {:error, String.t()}
  def decision(text, snapshot) when is_binary(text) do
    known = MapSet.new(snapshot.pending, & &1.id)

    with {:ok, json} <- object(text),
         {:ok, %{} = answer} <- decode(json),
         {:ok, ids} <- ids(Map.get(answer, "present")),
         [] <- Enum.reject(ids, &MapSet.member?(known, &1)) do
      {:ok, %{present: Enum.uniq(ids), reason: reason(Map.get(answer, "reason"))}}
    else
      {:ok, _not_an_object} -> {:error, "not a JSON object"}
      {:error, why} -> {:error, why}
      unknown when is_list(unknown) -> {:error, "unknown ids: #{Enum.join(unknown, ", ")}"}
    end
  end

  def decision(_text, _snapshot), do: {:error, "no text"}

  @doc """
  What a decision presents (ORC-5, ORC-8): the pending things it names that are
  still pending, in the order they became pending. An id no longer pending is
  skipped.
  """
  @spec choose([String.t()], [item()]) :: [item()]
  def choose(ids, items) do
    named = MapSet.new(ids)
    Enum.filter(items, &MapSet.member?(named, &1.id))
  end

  @doc """
  The fixed policy (ORC-9): the oldest watch event, or when there is none the
  oldest pending result — or nothing, when nothing is pending.
  """
  @spec fallback([item()]) :: item() | nil
  def fallback(items) do
    Enum.find(items, &(&1.kind == "event")) || List.first(items)
  end

  @doc """
  The request itself (ORC-1, ORC-4): opens `provider`'s stream with `messages`
  and `settings` — which offer no tools — and reads it to its end. Answers the
  model's whole text, or `{:error, reason}` for a request that failed or could
  not be opened (a missing key, PROV-7). Runs in the calling process, which is
  never the call's own.
  """
  @spec ask(module(), [map()], keyword()) :: {:ok, String.t()} | {:error, term()}
  def ask(provider, messages, settings) do
    tag = make_ref()
    settings = Keyword.delete(settings, :tools)

    case LLM.open(provider, self(), tag, messages, settings) do
      {:ok, stream} -> read(tag, stream, "")
      {:error, message} -> {:error, message}
    end
  end

  defp read(tag, stream, text) do
    receive do
      {^tag, {:delta, delta}} ->
        read(tag, stream, text <> delta)

      {^tag, {:done, _reason}} ->
        LLM.close(stream)
        {:ok, text}

      {^tag, {:error, reason}} ->
        LLM.close(stream)
        {:error, reason}

      # Reasoning and tool calls are not a decision, and none were offered.
      {^tag, _other} ->
        read(tag, stream, text)
    end
  end

  # The first `{` to the last `}`: a model that wraps its JSON in a fence or a
  # sentence is still read.
  defp object(text) do
    with {from, _} <- :binary.match(text, "{"),
         [_ | _] = closes <- :binary.matches(text, "}"),
         {to, _} = List.last(closes),
         true <- to > from do
      {:ok, binary_part(text, from, to - from + 1)}
    else
      _ -> {:error, "no JSON object"}
    end
  end

  defp decode(json) do
    case Jason.decode(json) do
      {:ok, value} -> {:ok, value}
      {:error, _} -> {:error, "not valid JSON"}
    end
  end

  defp ids(list) when is_list(list) do
    if Enum.all?(list, &(is_binary(&1) or is_integer(&1))),
      do: {:ok, Enum.map(list, &to_string/1)},
      else: {:error, "present holds something that is not an id"}
  end

  defp ids(_other), do: {:error, "no present list"}

  defp reason(text) when is_binary(text), do: text
  defp reason(_other), do: nil

  defp cut(nil, _chars), do: nil
  defp cut(text, chars) when is_binary(text), do: String.slice(text, 0, chars)

  defp positive(settings, key, default) do
    case Keyword.get(settings, key) do
      value when is_integer(value) and value > 0 -> value
      _ -> default
    end
  end
end
