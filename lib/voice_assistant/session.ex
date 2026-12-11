defmodule VoiceAssistant.Session do
  @moduledoc """
  The sessions on disk (SESS-7 to SESS-11, SESS-13, SESS-14; CONV-1, CONV-3,
  CONV-7, CONV-10).

  A session is one conversation that outlives the connection it was held over:
  a directory of its own under the data directory (`CONV-2`) holding its
  transcript, the active topic it asks Elia in (`specs/elia.md`, ELIA-13), and
  one directory per call beside them (`specs/recording.md`, REC-2). Nothing indexes the sessions — the directory is the list, and each
  transcript is read for what the list shows (`CONV-10`).

  It is deliberately not a database: this is one user's assistant on their own
  machine (`specs/README.md`), and a file can be read with `tail`, grepped, and
  cannot be corrupted into something unopenable by a crash.
  """

  @kinds ~w(call_start call_end state utterance_start utterance_end partial final reply tool_call tool_result error timing watch)

  # How much of the first thing said names a session (SESS-14), and what an id
  # may be, since a session's page is named by it (SESS-16).
  @title_chars 60
  @id ~r/\A[A-Za-z0-9_-]{1,64}\z/
  # What a topic's file may hold: an operator chat's id, and nothing else
  # (ELIA-13).
  @chat_id ~r/\A[A-Za-z0-9_-]{1,64}\z/

  @doc "The event kinds a transcript line may carry (CONV-2)."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc """
  The directory sessions live under (`CONV-1`): configuration, and a default
  that is the user's own data directory rather than the repository.
  """
  @spec data_dir() :: String.t()
  def data_dir do
    case Application.get_env(:voice_assistant, :data_dir) do
      dir when is_binary(dir) -> Path.expand(dir)
      _ -> Path.expand("~/.local/share/voice_assistant")
    end
  end

  @doc "A new session's id: URL-safe, because a session's page is named by it (SESS-16)."
  @spec new_id() :: String.t()
  def new_id, do: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)

  @doc """
  Begins a session (SESS-7, SESS-11): its directory exists and its transcript
  is empty. Answers with the id a call is started with.
  """
  @spec begin() :: String.t()
  def begin do
    File.mkdir_p!(data_dir())
    make(new_id())
  end

  defp make(id) do
    case File.mkdir(dir(id)) do
      :ok ->
        File.write!(transcript_path(id), "")
        id

      {:error, :eexist} ->
        make(new_id())

      {:error, reason} ->
        raise File.Error, reason: reason, action: "create directory", path: dir(id)
    end
  end

  @doc """
  Whether a session is on disk.

  An id that is not one — a path, an empty string — is not a session, and is
  never joined into one: what a page names a session with reaches the
  filesystem here and nowhere else (`SESS-16`).
  """
  @spec exists?(term()) :: boolean()
  def exists?(id), do: id?(id) and File.exists?(transcript_path(id))

  @doc "A session's own directory."
  @spec dir(String.t()) :: String.t()
  def dir(id), do: Path.join(data_dir(), id)

  @doc "A session's transcript: the one file in its directory (CONV-1)."
  @spec transcript_path(String.t()) :: String.t()
  def transcript_path(id), do: Path.join(dir(id), "transcript.ndjson")

  @doc """
  Where a session keeps the active topic it asks Elia in (ELIA-13): a file of its
  own in the session's directory, beside its transcript and the record of each
  call (REC-2).
  """
  @spec topic_path(String.t()) :: String.t()
  def topic_path(id), do: Path.join(dir(id), "topic")

  @doc """
  The session's active topic (ELIA-12, ELIA-13): the operator chat its asks go to
  on Elia's side, or `nil` when it has none.

  A session that has asked Elia nothing has no topic, and neither does one whose
  file holds something that is not a chat id — an older file, or one a crash left
  half written (`specs/elia.md`, ## Stored data). The next ask then starts a chat
  and rewrites it, so what is read here is never a shape to migrate.
  """
  @spec topic(term()) :: String.t() | nil
  def topic(id) do
    with true <- id?(id),
         {:ok, text} <- File.read(topic_path(id)) do
      chat_id(String.trim(text))
    else
      _none -> nil
    end
  end

  @doc """
  Makes `chat` the session's active topic (ELIA-12, ELIA-16): the operator chat
  its next ask continues.

  A session that is not on disk keeps nothing, which is not an error: the ask
  that wrote it happened either way.
  """
  @spec put_topic(term(), String.t()) :: :ok | {:error, term()}
  def put_topic(id, chat) when is_binary(chat) do
    if id?(id), do: File.write(topic_path(id), chat), else: :ok
  end

  # What a topic is: a chat id, and nothing else. A file holding anything but one
  # is read as no topic rather than joined into a URL.
  defp chat_id(text) do
    if Regex.match?(@chat_id, text), do: text, else: nil
  end

  @doc """
  One transcript line (CONV-2, CONV-8, CONV-9): when the event happened both as
  wall-clock time and as the milliseconds since the call started, the call it
  belongs to, its kind, and the event's own fields.
  """
  @spec line(String.t(), non_neg_integer(), String.t(), map()) :: map()
  def line(call, since_ms, kind, fields \\ %{}) do
    Map.merge(
      %{"at" => timestamp(), "ms" => since_ms, "call" => call, "kind" => kind},
      stringify(fields)
    )
  end

  @doc "Appends one line, and nothing rewrites what is already there (CONV-3)."
  @spec append(String.t(), map()) :: :ok
  def append(id, line) do
    File.write!(transcript_path(id), [Jason.encode!(line), "\n"], [:append])
  end

  @doc """
  A session's transcript, oldest line first (CONV-7).

  A line the writer did not finish — a call that was killed while writing one —
  is skipped rather than failing the read, so a crash costs the line it was
  writing and nothing else.
  """
  @spec read(String.t()) :: [map()]
  def read(id) do
    case File.read(transcript_path(id)) do
      {:ok, body} ->
        body |> String.split("\n", trim: true) |> Enum.flat_map(&decode/1)

      {:error, _reason} ->
        []
    end
  end

  defp decode(line) do
    case Jason.decode(line) do
      {:ok, event} when is_map(event) -> [event]
      _ -> []
    end
  end

  @doc "Every session, newest use first (SESS-13)."
  @spec list() :: [map()]
  def list do
    data_dir()
    |> entries()
    |> Enum.filter(&exists?/1)
    |> Enum.map(&summary/1)
    |> Enum.sort_by(&used_at/1, :desc)
  end

  # A session's last use, as a number rather than as its `DateTime`: sorting the
  # structs compares their fields in key order, which is not their order in time
  # — 2026-12-31 sorts after 2027-01-01, whose day is smaller (SESS-13).
  defp used_at(%{last_used_at: %DateTime{} = at}), do: DateTime.to_unix(at, :millisecond)
  defp used_at(_summary), do: 0

  @doc """
  What a session's page and the list of them show (SESS-7, SESS-13, SESS-14):
  its id, the name its transcript gives it, when it was created, when it was
  last used, and how much it holds.
  """
  @spec summary(String.t()) :: map()
  def summary(id), do: summary(id, read(id))

  @doc "A session's summary, from a transcript already read."
  @spec summary(String.t(), [map()]) :: map()
  def summary(id, lines) do
    %{
      id: id,
      title: title(lines),
      created_at: created_at(id, lines),
      last_used_at: last_used_at(id, lines),
      lines: length(lines)
    }
  end

  @doc """
  What a session is called (SESS-14): the first thing the user said in it, as
  one line. A session nothing has been said in yet has no name.
  """
  @spec title([map()]) :: String.t() | nil
  def title(lines) do
    case Enum.find_value(lines, &final/1) do
      nil -> nil
      transcript -> transcript |> one_line() |> String.slice(0, @title_chars)
    end
  end

  defp final(%{"kind" => "final", "transcript" => transcript}) when is_binary(transcript),
    do: transcript

  defp final(_line), do: nil

  @doc """
  What was said in a session, as its page shows it (SESS-12): the user's
  transcripts and the assistant's replies, in order. The clauses one reply was
  cut into are one turn, and nothing else in a transcript is a turn.
  """
  @spec turns([map()]) :: [{:user | :assistant, String.t()}]
  def turns(lines) do
    lines
    |> Enum.reduce([], fn
      %{"kind" => "final", "transcript" => transcript}, turns when is_binary(transcript) ->
        [{:user, transcript} | turns]

      %{"kind" => "reply", "text" => text}, [{:assistant, said} | rest] when is_binary(text) ->
        [{:assistant, join(said, text)} | rest]

      %{"kind" => "reply", "text" => text}, turns when is_binary(text) ->
        [{:assistant, text} | turns]

      _line, turns ->
        turns
    end)
    |> Enum.reverse()
  end

  ## the watch a session keeps (specs/monitor.md, MON-2, MON-11)

  @doc """
  Where a session keeps the watch that follows its topic (`specs/monitor.md`,
  MON-2): a file of its own beside the topic (ELIA-13), holding the chat it
  watches, the messages already presented, the status last read, when it started
  and when it last said something.
  """
  @spec watch_path(String.t()) :: String.t()
  def watch_path(id), do: Path.join(dir(id), "watch")

  @doc "Where a session keeps the events no call has taken yet (MON-11)."
  @spec events_path(String.t()) :: String.t()
  def events_path(id), do: Path.join(dir(id), "events.ndjson")

  @doc """
  The watch the session keeps (MON-2), or `nil` when it keeps none.

  A file that does not decode is read as no watch rather than failing the call
  that reads it, and the next ask starts one again (`specs/monitor.md`,
  ## Stored data).
  """
  @spec watch(term()) :: map() | nil
  def watch(id) do
    with true <- id?(id),
         {:ok, text} <- File.read(watch_path(id)),
         {:ok, record} when is_map(record) <- Jason.decode(text) do
      record
    else
      _none -> nil
    end
  end

  @doc "Keeps the session's watch on disk, which is what a restart resumes (MON-2)."
  @spec put_watch(term(), map()) :: :ok | {:error, term()}
  def put_watch(id, record) when is_map(record) do
    if id?(id), do: File.write(watch_path(id), Jason.encode!(record)), else: :ok
  end

  @doc "A watch that has stopped is kept nowhere (MON-16)."
  @spec delete_watch(term()) :: :ok
  def delete_watch(id) do
    if id?(id), do: File.rm(watch_path(id))

    :ok
  end

  @doc """
  Keeps an event for the next call in the session (MON-11): one NDJSON line each,
  appended as the event happens and nothing rewriting it (CONV-3).
  """
  @spec keep_event(term(), map()) :: :ok
  def keep_event(id, event) when is_map(event) do
    if id?(id), do: File.write(events_path(id), [Jason.encode!(event), "\n"], [:append])

    :ok
  end

  @doc """
  Keeps these events among the ones no call has taken, without writing one that
  is already there (MON-11, MON-13): a call that did not present an event puts it
  back, and the event it was handed at its start is already on the list.
  """
  @spec keep_events(term(), [map()]) :: :ok
  def keep_events(id, events) do
    held = kept_events(id)
    known = MapSet.new(held, &Map.get(&1, "id"))

    case Enum.reject(events, &MapSet.member?(known, Map.get(&1, "id"))) do
      [] -> :ok
      fresh -> File.write(events_path(id), Enum.map(held ++ fresh, &[Jason.encode!(&1), "\n"]))
    end
  end

  @doc "The events a session kept and no call has taken (MON-11), oldest first."
  @spec kept_events(term()) :: [map()]
  def kept_events(id) do
    with true <- id?(id),
         {:ok, body} <- File.read(events_path(id)) do
      body |> String.split("\n", trim: true) |> Enum.flat_map(&decode/1)
    else
      _none -> []
    end
  end

  @doc """
  Drops the events a call presented (MON-12), and nothing else, so what is left
  is what a later call still has to say.
  """
  @spec drop_events(term(), [String.t()]) :: :ok
  def drop_events(id, ids) do
    with true <- id?(id),
         {:ok, _body} <- File.read(events_path(id)) do
      taken = MapSet.new(ids)

      case Enum.reject(kept_events(id), &MapSet.member?(taken, Map.get(&1, "id"))) do
        [] -> File.rm(events_path(id))
        rest -> File.write(events_path(id), Enum.map(rest, &[Jason.encode!(&1), "\n"]))
      end

      :ok
    else
      _none -> :ok
    end
  end

  ## when a session was created, and when it was last used

  # SESS-7: a session began when the first thing in it happened, and a session
  # nothing has happened in yet is as old as the file it was created with.
  defp created_at(id, []), do: mtime(id)
  defp created_at(_id, [first | _]), do: parse(first["at"])

  defp last_used_at(id, []), do: mtime(id)
  defp last_used_at(_id, lines), do: lines |> List.last() |> Map.get("at") |> parse()

  defp mtime(id) do
    case File.stat(transcript_path(id), time: :posix) do
      {:ok, %File.Stat{mtime: posix}} -> DateTime.from_unix!(posix)
      {:error, _reason} -> nil
    end
  end

  defp parse(nil), do: nil

  defp parse(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _offset} -> at
      _ -> nil
    end
  end

  ## bookkeeping

  defp timestamp do
    DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
  end

  defp stringify(fields), do: Map.new(fields, fn {key, value} -> {to_string(key), value} end)

  defp one_line(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp join("", text), do: text
  defp join(said, text), do: said <> " " <> text

  defp entries(dir) do
    case File.ls(dir) do
      {:ok, entries} -> entries
      {:error, _reason} -> []
    end
  end

  defp id?(id), do: is_binary(id) and Regex.match?(@id, id)
end
