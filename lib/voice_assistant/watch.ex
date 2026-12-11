defmodule VoiceAssistant.Watch do
  @moduledoc """
  The watch a session keeps on the chat it asked (`specs/monitor.md`, MON-1 to
  MON-18).

  An ask answers once (ELIA-14) and the chat it went to carries on working. A
  watch is what keeps the caller informed after that answer: a process of the
  session's own, registered by its id and supervised apart from the calls
  (MON-2), which reads the chat every `:elia_monitor_ms` (MON-3) and makes what
  the caller has not heard an event (MON-4, MON-9). A chat that says nothing for
  `:elia_heartbeat_ms` is asked for an update through the operator route an ask
  posts to (MON-6), so what the caller hears is Elia's own answer rather than a
  canned line.

  An event is written to the session's transcript as a final carrying `input:
  "event"` — the shape a background result has (ASYNC-5, CONV-12), so the model
  is handed it by the same history that hands it a result — and kept in the
  session's directory for a call to take (MON-11). While a call of the session is
  up it is broadcast to it as well, and the call presents it when it is free
  (MON-10, MON-14).

  The watch outlives the calls of its session, and the next call of that session
  resumes one a restart interrupted (MON-2), so a job that runs for an hour is
  still watched across a deploy.
  """

  use GenServer

  alias VoiceAssistant.Session
  alias VoiceAssistant.Tools.Elia

  @default_monitor_ms 120_000
  @default_heartbeat_ms 600_000
  @default_update_wait_ms 30_000
  @default_failures 5
  @default_max_ms 7_200_000

  # MON-6: what a chat that has gone quiet is asked. It is a message like any
  # other, so the answer is Elia's own words and lands in the chat it is about.
  @default_question "Wat is de stand van het werk? Antwoord in één of twee zinnen."

  @doc """
  Starts the session's watch on `chat`, or moves the watch it has to that chat
  (MON-1).

  A watch already on `chat` is kept and told that what its chat holds has been
  presented (MON-5): the reply an ask has just answered is not news. A watch on
  another chat is stopped and replaced, because a session watches one chat and
  that is the one it is talking in (ELIA-12, ELIA-16).
  """
  @spec start(String.t(), String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def start(session, chat, settings \\ [])

  def start(session, chat, settings) when is_binary(session) and is_binary(chat) do
    case whereis(session) do
      nil ->
        start_fresh(session, chat, settings)

      pid ->
        case GenServer.call(pid, {:sync, chat}, 60_000) do
          :ok ->
            {:ok, pid}

          :other_chat ->
            _stopped = stop(session)
            start_fresh(session, chat, settings)
        end
    end
  end

  def start(_session, _chat, _settings), do: {:error, :no_topic}

  # A watch's entry can outlive it by a moment, so a registration that is refused
  # is tried once more rather than failing an ask on a race (MON-1).
  defp start_fresh(session, chat, settings) do
    case DynamicSupervisor.start_child(
           VoiceAssistant.WatchSupervisor,
           {__MODULE__, {session, chat, settings}}
         ) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, pid}} ->
        if Process.alive?(pid), do: {:ok, pid}, else: start_fresh_again(session, chat, settings)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp start_fresh_again(session, chat, settings) do
    Process.sleep(20)
    start_fresh(session, chat, settings)
  end

  @doc """
  Stops the session's watch (MON-16), answering whether there was one to stop
  (MON-17).
  """
  @spec stop(String.t()) :: :stopped | :none
  def stop(session) when is_binary(session) do
    case whereis(session) do
      nil ->
        :none

      pid ->
        # The watch answers before it is gone, so this waits for the process to
        # be down as well: a caller that asks again right after is told there is
        # nothing left to stop (MON-17).
        ref = Process.monitor(pid)

        case GenServer.call(pid, {:stop, "asked"}, 60_000) do
          :stopped ->
            receive do
              {:DOWN, ^ref, :process, ^pid, _reason} -> :stopped
            after
              5_000 -> :stopped
            end
        end
    end
  end

  def stop(_session), do: :none

  @doc """
  Resumes the watch a restart of the server interrupted (MON-2).

  A call of a session that kept a watch record starts that watch again, on the
  same chat and from the same point — the messages it had already told the
  caller about are not told again — so a job that runs for an hour is still
  watched after a deploy. A session whose watch is running keeps the one it has.
  """
  @spec resume(String.t(), keyword()) :: :ok
  def resume(session, settings) when is_binary(session) do
    case {whereis(session), Session.watch(session)} do
      {nil, %{"chat" => chat}} when is_binary(chat) -> _started = start(session, chat, settings)
      _none -> :ok
    end
  end

  def resume(_session, _settings), do: :ok

  @doc "Whether the session has a watch running (MON-2)."
  @spec watching?(String.t()) :: boolean()
  def watching?(session), do: whereis(session) != nil

  @doc """
  The watch's own record (MON-2): the chat it watches, how much of it was
  presented, the status it last read, and when it started.
  """
  @spec record(String.t()) :: map() | nil
  def record(session) when is_binary(session) do
    case whereis(session) do
      nil -> nil
      pid -> GenServer.call(pid, :record, 5_000)
    end
  end

  def record(_session), do: nil

  ## the process

  def child_spec({session, chat, settings}) do
    %{
      id: {__MODULE__, session},
      start: {__MODULE__, :start_link, [{session, chat, settings}]},
      restart: :temporary,
      shutdown: 5_000
    }
  end

  def start_link({session, chat, settings}) do
    GenServer.start_link(__MODULE__, {session, chat, settings}, name: via(session))
  end

  defp via(session), do: {:via, Registry, {VoiceAssistant.WatchRegistry, session}}

  # A registry entry outlives the process by a moment — the partition removes it
  # as it handles the death — so a pid that is already down is no watch at all
  # (MON-2, MON-17).
  defp whereis(session) do
    case Registry.lookup(VoiceAssistant.WatchRegistry, session) do
      [{pid, _value}] -> if Process.alive?(pid), do: pid, else: nil
      [] -> nil
    end
  end

  @impl true
  def init({session, chat, settings}) do
    now = now_ms()

    state = %{
      session: session,
      chat: chat,
      settings: settings,
      monitor_ms: positive(settings, :elia_monitor_ms, @default_monitor_ms),
      heartbeat_ms: positive(settings, :elia_heartbeat_ms, @default_heartbeat_ms),
      update_wait_ms: positive(settings, :elia_update_wait_ms, @default_update_wait_ms),
      failures: positive(settings, :elia_monitor_failures, @default_failures),
      max_ms: positive(settings, :elia_watch_max_ms, @default_max_ms),
      question: question(settings),
      seen: 0,
      status: nil,
      quiet_at: now,
      started_at: now,
      failed: 0,
      stop?: false,
      stop_reason: nil,
      timer: nil
    }

    state =
      state
      |> resume()
      |> log("watch", "watching chat #{chat}", %{chat: chat})
      |> write("start", %{chat: chat})
      |> persist()

    {:ok, schedule(state)}
  end

  @impl true
  def handle_call({:sync, chat}, _from, state) do
    if chat == state.chat do
      {:reply, :ok, state |> sync() |> persist()}
    else
      {:reply, :other_chat, state}
    end
  end

  def handle_call(:record, _from, state) do
    {:reply,
     %{
       chat: state.chat,
       seen: state.seen,
       status: state.status,
       started_at: state.started_at,
       failed: state.failed
     }, state}
  end

  def handle_call({:stop, reason}, _from, state) do
    {:stop, :normal, :stopped, finish(state, reason)}
  end

  @impl true
  def handle_info(:poll, state) do
    state = poll(%{state | timer: nil})

    cond do
      state.stop? ->
        {:stop, :normal, finish(state, state.stop_reason)}

      now_ms() - state.started_at >= state.max_ms ->
        {:stop, :normal, finish(state, "deadline")}

      true ->
        {:noreply, schedule(state)}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    :ok
  end

  ## reading the chat (MON-3 to MON-7)

  # MON-2: a watch that was already there when the server restarted resumes from
  # the record the session kept, so the messages it had already told the caller
  # about are not told again.
  defp resume(state) do
    case Session.watch(state.session) do
      %{"chat" => chat} = record when chat == state.chat ->
        %{
          state
          | seen: count(record["seen"]),
            status: record["status"],
            quiet_at: count(record["quiet_at"]),
            started_at: count(record["started_at"])
        }

      _none ->
        sync(state)
    end
  end

  # MON-5: what the chat holds now is what the caller has been told — the reply
  # an ask answered is a message like any other, and it is not news.
  defp sync(state) do
    case Elia.read_chat(state.chat, state.settings) do
      {:ok, chat} -> presented(state, chat)
      {:error, _reason} -> state
    end
  end

  defp poll(state) do
    case Elia.read_chat(state.chat, state.settings) do
      {:ok, chat} -> chat |> read(state) |> Map.put(:failed, 0) |> persist()
      {:error, reason} -> fail(state, reason)
    end
  end

  defp read(chat, state) do
    messages = List.wrap(Map.get(chat, "messages", []))
    status = Map.get(chat, "status")
    fresh = Enum.drop(messages, state.seen)

    cond do
      # MON-4: a message the caller has not been told, and the status it came
      # with.
      fresh != [] ->
        state
        |> presented(chat)
        |> news(texts(fresh), status)

      # MON-4: the chat's status changed with nothing said.
      status != state.status ->
        state
        |> presented(chat)
        |> news([], status)

      # MON-6: quiet for long enough that the caller deserves to be asked about.
      now_ms() - state.quiet_at >= state.heartbeat_ms ->
        ask_update(state)

      true ->
        state
    end
  end

  # MON-6, MON-7: the update question goes to the chat as an ask posts a text,
  # and its answer is read for at most `:elia_update_wait_ms` — a chat that has
  # not answered by then is read again at the next interval rather than waited
  # on.
  defp ask_update(state) do
    question = state.question

    with {:ok, id} <- Elia.post(question, state.chat, state.settings),
         {:ok, answer} <- Elia.reply(id, question, state.settings, state.update_wait_ms) do
      # The question and its answer are in the chat by now, so one read takes
      # both as presented and neither is told to the caller as news (MON-4,
      # MON-12).
      state = sync(state)

      if answer == Elia.no_reply() do
        %{state | quiet_at: now_ms()}
      else
        news(state, [answer], state.status)
      end
    else
      {:error, reason} -> fail(state, reason)
    end
  end

  ## what the caller is told (MON-9, MON-15)

  defp news(state, [], status) do
    text =
      "The chat you asked (#{state.chat}) is now #{status}. Tell the user what " <>
        "that means for what they asked Elia to do, in one sentence."

    emit(state, "news", text, %{chat: state.chat, status: status, messages: 0})
  end

  defp news(state, texts, status) do
    said = texts |> Enum.map_join("\n", &"  - #{&1}")

    text =
      "The chat you asked (#{state.chat}) has said more since you were answered " <>
        "(status #{status}):\n#{said}\n" <>
        "Tell the user what it says in your own words, briefly, and stop there."

    emit(state, "news", text, %{chat: state.chat, status: status, messages: length(texts)})
  end

  # MON-9: the event is a line of the session's transcript and an event on disk
  # for the next call, written in one go. It is a final carrying `input: "event"`
  # (ASYNC-5, CONV-12), so the model is handed it by the same history that hands
  # it a background result, and a reader that predates it reads it as a turn.
  defp emit(state, source, text, figures) do
    id = new_id()
    at = now_ms()

    line =
      Session.line("watch", 0, "final", %{
        transcript: text,
        characters: String.length(text),
        input: "event",
        id: id,
        source: source,
        chat: state.chat
      })

    # The line and the kept event are the shapes a file holds — string keys —
    # and a call of the session is handed the shape the code works with
    # (MON-9, MON-10).
    event = %{id: id, at: at, source: source, chat: state.chat, text: text, line: line}

    _ = Session.append(state.session, line)
    _ = Session.keep_event(state.session, held(event))

    broadcast(state.session, {:watch_event, event})

    state
    |> log("watch", "#{source}: #{text}", Map.merge(figures, %{event: source, id: id}))
    |> persist()
  end

  # MON-11: the shape an event is kept in, which is what the next call reads.
  defp held(event) do
    %{
      "id" => event.id,
      "at" => event.at,
      "source" => event.source,
      "chat" => event.chat,
      "text" => event.text
    }
  end

  ## failing, and stopping (MON-8, MON-16)

  # MON-8: a read that fails or a post that is refused is logged and tried again
  # at the next interval, and enough of them in a row stop the watch rather than
  # leaving one that cannot see anything running for hours.
  defp fail(state, reason) do
    failed = state.failed + 1

    state =
      state
      |> log("watch", "failed: #{inspect(reason)}", %{failed: failed})
      |> Map.put(:failed, failed)

    if failed >= state.failures do
      %{state | stop?: true, stop_reason: "failed: #{inspect(reason)}"}
    else
      state
    end
  end

  # MON-16: a watch that stops says why, and keeps nothing to resume from.
  defp finish(state, reason) do
    if state.timer, do: Process.cancel_timer(state.timer)

    state
    |> write("stopped", %{chat: state.chat, reason: reason})
    |> log("watch", "stopped: #{reason}", %{chat: state.chat, reason: reason})

    Session.delete_watch(state.session)

    state
  end

  ## bookkeeping

  defp presented(state, chat) do
    messages = List.wrap(Map.get(chat, "messages", []))

    %{
      state
      | seen: length(messages),
        status: Map.get(chat, "status"),
        quiet_at: now_ms()
    }
  end

  # MON-2: what a restart resumes from. A watch's own record, beside the topic it
  # follows (ELIA-13).
  defp persist(state) do
    _ =
      Session.put_watch(state.session, %{
        chat: state.chat,
        seen: state.seen,
        status: state.status,
        quiet_at: state.quiet_at,
        started_at: state.started_at
      })

    state
  end

  # MON-18: the page's log, while a call of the session is up to show it.
  defp log(state, kind, text, figures) do
    broadcast(state.session, {:watch_log, "watch", kind, text, figures})
    state
  end

  # MON-18: a watch's own lines go to the session's transcript too, so what it
  # did is readable beside what the calls said.
  defp write(state, event, fields) do
    line = Session.line("watch", 0, "watch", Map.merge(%{event: event}, fields))
    _ = Session.append(state.session, line)

    state
  end

  defp broadcast(session, message) do
    Phoenix.PubSub.broadcast(VoiceAssistant.PubSub, "session:" <> session, message)

    :ok
  end

  defp schedule(state) do
    %{state | timer: Process.send_after(self(), :poll, state.monitor_ms)}
  end

  defp texts(messages), do: Enum.map(messages, &text/1)

  # A message as the chat answers it (EAPI-26): the text of its content, whatever
  # else it carries, on one line.
  defp text(%{"content" => content}) when is_binary(content), do: one_line(content)

  defp text(%{"content" => content}) when is_list(content) do
    content
    |> Enum.filter(&is_map/1)
    |> Enum.filter(&(Map.get(&1, "type") == "text"))
    |> Enum.map_join("\n", &to_string(Map.get(&1, "text", "")))
    |> one_line()
  end

  defp text(message) when is_binary(message), do: one_line(message)
  defp text(_message), do: ""

  defp one_line(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp question(settings) do
    case Keyword.get(settings, :elia_update_question) do
      text when is_binary(text) and text != "" -> text
      _none -> @default_question
    end
  end

  defp positive(settings, key, default) do
    case Keyword.get(settings, key) do
      value when is_integer(value) and value > 0 -> value
      _none -> default
    end
  end

  defp count(value) when is_integer(value) and value >= 0, do: value
  defp count(_value), do: 0

  defp now_ms, do: System.system_time(:millisecond)

  defp new_id, do: Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)
end
