defmodule VoiceAssistant.Tools.Elia do
  @moduledoc """
  Elia's Operator API, as the two tools that reach it (`specs/elia.md`, ELIA-1 to
  ELIA-16).

  Elia is the coding agent on this machine — it does work in a project folder and
  says what it did — and the chat on its side a text becomes a message in is a
  *topic*: the conversation with Elia that the caller is having. `ask_elia`
  continues the session's active topic and `start_elia_topic` opens a new one
  (`VoiceAssistant.Tools.Elia.Ask`, `VoiceAssistant.Tools.Elia.Topic`), and what
  they share is here.

  The API is a door rather than a call: a text is posted as one plain-text
  request, which answers the id of the operator chat it went to (EAPI-1), and the
  operator's answer is read from that chat's messages (EAPI-26). So a tool posts
  and then reads, and the first ask of a topic posts with no chat named, which
  starts one (EAPI-4) — the id it answers is the session's topic from then on
  (ELIA-12, ELIA-13).

  What the model is given is the operator's own words and nothing else: not its
  reasoning, not the calls it made, and no summary written here (ELIA-10). No
  chat, no call and no operation of Elia's ever reaches this side, so nothing
  here changes when Elia gains one.

  A text is posted once and never posted again (ELIA-3): Elia's turn carries on
  whether or not this side hears about it, so what follows a failed post is the
  answer and not a retry. What bounds the read is the call's task deadline,
  `:task_timeout_ms` (ASYNC-14, TOOL-9), since both tools are asynchronous
  (ASYNC-1) and the turn's deadline is not theirs.

  What it can reach is Elia and nothing else — one route and the chat it names,
  no shell, no file and no jail of its own. What Elia then does is Elia's
  business, and the grant that offers these tools is what authorises it:
  `elia:operate` is the capability, and it is coarse (TOOL-1, TOOL-4).
  """

  alias VoiceAssistant.Session
  alias VoiceAssistant.Tools
  alias VoiceAssistant.Watch

  # Elia's own development server, which is where it runs on this machine.
  @default_url "http://localhost:7000/api/elia"
  @default_poll_ms 500

  # ELIA-14: what a chat that ran the text without the operator saying anything
  # is answered as — something the assistant can say instead of waiting on.
  @no_reply "Elia's turn ended without anything said."

  @doc """
  What a chat that ran the text without the operator saying anything is answered
  as (ELIA-14) — something the assistant can say rather than wait on.
  """
  @spec no_reply() :: String.t()
  def no_reply, do: @no_reply

  @doc "The capability both tools need, and the only one they need (ELIA-1, ELIA-15)."
  @spec capability() :: String.t()
  def capability, do: "elia:operate"

  @doc "The arguments both tools take: the text for Elia, and nothing else (ELIA-2, ELIA-15)."
  @spec parameters() :: map()
  def parameters do
    %{
      "type" => "object",
      "properties" => %{
        "text" => %{"type" => "string", "description" => "What to tell Elia."}
      },
      "required" => ["text"],
      "additionalProperties" => false
    }
  end

  @doc """
  Posts `text` for Elia and answers the operator's reply (ELIA-3, ELIA-14).

  The tool that asked decides the topic: `ask_elia` posts with the session's
  active topic named, so it continues that chat, and `start_elia_topic` posts
  with none named, which starts a chat (ELIA-12, ELIA-16).
  """
  @spec run(String.t(), map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def run(tool, arguments, settings) do
    case text(arguments) do
      "" -> {:error, :no_text}
      text -> ask(tool, text, settings)
    end
  end

  @doc "The text the model sent, or `\"\"` when there is none to send (ELIA-8)."
  @spec text(map()) :: String.t()
  def text(arguments) do
    case Map.get(arguments, "text") do
      text when is_binary(text) -> String.trim(text)
      _none -> ""
    end
  end

  @doc "The session's active topic (ELIA-13), or `nil` when it has none."
  @spec topic(keyword()) :: String.t() | nil
  def topic(settings), do: Session.topic(Keyword.get(settings, :session))

  defp ask(tool, text, settings) do
    session = Keyword.get(settings, :session)
    chat = if tool == "start_elia_topic", do: nil, else: topic(settings)

    with {:ok, id} <- post(text, chat, settings) do
      # ELIA-12, ELIA-16: the chat the text went to is the session's topic from
      # now on, whether this ask started it or continued it.
      _kept = Session.put_topic(session, id)

      answer = reply(id, text, settings)

      # MON-1, MON-5: the session watches the chat it is talking in from the
      # answer on — the reply this ask just answered is not news, and a chat
      # that carries on working is followed rather than left (specs/monitor.md).
      _watch = Watch.start(session, id, settings)

      answer
    end
  end

  # One request, and no second one (ELIA-3): `retry: false`, since Elia's own
  # turn carries on regardless and a retry would spend the deadline twice.
  # No proxy, as for a stage that reaches a service on this machine (PIPER-7):

  # the environment's proxy is not what reaches Elia, and an install behind one
  # would otherwise fail to see a service beside it.
  @doc """
  Posts `text` to a chat — the one `chat` names, or a new one when it is `nil` —
  and answers the id of the chat it went to (ELIA-3, EAPI-1). This is the one
  post an ask makes and the one a watch makes (MON-3, MON-6).
  """
  @spec post(String.t(), String.t() | nil, keyword()) :: {:ok, String.t()} | {:error, term()}
  def post(text, chat, settings) do
    request =
      [
        url: url(settings) <> chat_query(chat),
        body: text,
        headers: [{"content-type", "text/plain"}, {"x-elia-token", token(settings)}],
        decode_body: false,
        retry: false
      ]
      |> put_plug(settings)

    case Req.post(request) do
      {:ok, %{status: 202, body: body}} -> started(body)
      {:ok, %{status: 401}} -> {:error, :token_refused}
      {:ok, %{status: 404}} -> {:error, :no_such_chat}
      {:ok, %{status: 409}} -> {:error, :text_not_taken}
      {:ok, %{status: 422}} -> {:error, :nothing_to_say}
      {:ok, %{status: 429}} -> {:error, :queue_full}
      {:ok, %{status: 503}} -> {:error, :chat_unavailable}
      {:ok, %{status: status}} -> {:error, {:elia, status}}
      {:error, reason} -> {:error, {:unreachable, reason}}
    end
  end

  # EAPI-1: a text that was taken answers the id of the chat it became a message
  # in, and nothing else is an answer to a post.
  defp started(body) do
    case Jason.decode(body) do
      {:ok, %{"chat_id" => id}} when is_binary(id) and id != "" -> {:ok, id}
      _other -> {:error, {:elia, :no_chat_id}}
    end
  end

  # ELIA-14: the read of that chat, until its turn is no longer running and the
  # operator has said something, and never past the task's deadline (ASYNC-14).
  @doc """
  Reads `id` until the operator has answered `text` and its turn is over
  (ELIA-14), waiting at most `wait_ms` — the task's deadline when it is `nil`,
  which is what an ask waits (ASYNC-14), and a watch's own shorter wait for the
  answer to an update question (MON-7).
  """
  @spec reply(String.t(), String.t(), keyword(), non_neg_integer() | nil) ::
          {:ok, String.t()} | {:error, term()}
  def reply(id, text, settings, wait_ms \\ nil) do
    deadline = System.monotonic_time(:millisecond) + (wait_ms || Tools.task_timeout_ms(settings))

    wait(id, text, settings, deadline)
  end

  defp wait(id, text, settings, deadline) do
    case read_chat(id, settings) do
      {:ok, %{"status" => status} = chat} ->
        case said(chat, text) do
          {:said, reply} when status != "working" -> {:ok, reply}
          # ELIA-14: a turn that is no longer running has nothing more to say —
          # it ended without a word, or the text never became a message at all,
          # as in a chat paused on a limit nobody here will lift.
          _nothing when status != "working" -> {:ok, @no_reply}
          _still_running -> again(id, text, settings, deadline)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp again(id, text, settings, deadline) do
    if System.monotonic_time(:millisecond) >= deadline do
      {:error, :elia_timeout}
    else
      Process.sleep(poll_ms(settings))

      wait(id, text, settings, deadline)
    end
  end

  # EAPI-26: a chat's messages, oldest first, with its status.
  @doc """
  One read of a chat (EAPI-26, MON-3): its messages, oldest first, and the status
  of the turn they belong to.
  """
  @spec read_chat(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def read_chat(id, settings) do
    request =
      [
        url: messages_url(id, settings),
        headers: [{"x-elia-token", token(settings)}],
        decode_body: false,
        retry: false
      ]
      |> put_plug(settings)

    case Req.get(request) do
      {:ok, %{status: 200, body: body}} -> decode(body)
      {:ok, %{status: 401}} -> {:error, :token_refused}
      {:ok, %{status: 404}} -> {:error, :no_such_chat}
      {:ok, %{status: status}} -> {:error, {:elia, status}}
      {:error, reason} -> {:error, {:unreachable, reason}}
    end
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, chat} when is_map(chat) -> {:ok, chat}
      _other -> {:error, {:elia, :not_a_chat}}
    end
  end

  # ELIA-14: the last thing the operator said after this text, which is the
  # reply — and nothing until the turn that told us is over.
  defp said(chat, text) do
    messages = Map.get(chat, "messages", [])

    case position(messages, text) do
      nil ->
        :waiting

      index ->
        case operator_text(Enum.drop(messages, index + 1)) do
          nil -> :waiting
          reply -> {:said, reply}
        end
    end
  end

  # Where the text became a message: the last user message that says it, since a
  # later one is a later ask than this.
  defp position(messages, text) do
    messages
    |> Enum.with_index()
    |> Enum.filter(fn {message, _index} -> ours?(message, text) end)
    |> List.last()
    |> case do
      nil -> nil
      {_message, index} -> index
    end
  end

  defp ours?(%{"role" => "user"} = message, text), do: message_text(message) == text
  defp ours?(_message, _text), do: false

  # ELIA-10: what the operator said — its text blocks, in order — and never its
  # reasoning or the calls it made.
  defp operator_text(messages) do
    Enum.reduce(messages, nil, fn
      %{"role" => "assistant"} = message, said ->
        case message_text(message) do
          "" -> said
          text -> text
        end

      _message, said ->
        said
    end)
  end

  defp message_text(%{"content" => blocks}) when is_list(blocks) do
    blocks
    |> Enum.filter(&(is_map(&1) and Map.get(&1, "type") == "text"))
    |> Enum.map_join("\n", &text_of/1)
    |> String.trim()
  end

  defp message_text(_message), do: ""

  defp text_of(block) do
    case Map.get(block, "text") do
      text when is_binary(text) -> text
      _none -> ""
    end
  end

  # EAPI-23: the topic is a query parameter, and a request that names none starts
  # a chat (EAPI-4).
  defp chat_query(nil), do: ""
  defp chat_query(chat), do: "?chat_id=" <> URI.encode_www_form(chat)

  # EAPI-26: the chat's messages are the route under the one ELIA-3 posts to, so
  # one setting names both (ELIA-5).
  defp messages_url(chat, settings),
    do: url(settings) <> "/chats/" <> URI.encode_www_form(chat) <> "/messages"

  # ELIA-11: the client is configuration, so a test offers an in-process `Plug`
  # in Elia's place and no test reaches the network (HARNESS-5).
  defp put_plug(request, settings) do
    case Keyword.get(settings, :plug) do
      nil -> request
      plug -> Keyword.put(request, :plug, plug)
    end
  end

  defp url(settings) do
    case Keyword.get(settings, :elia_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _none -> @default_url
    end
  end

  # ELIA-5: the token comes from configuration, which reads it from the
  # environment — never from this repo.
  defp token(settings) do
    case Keyword.get(settings, :elia_token) do
      token when is_binary(token) -> token
      _none -> ""
    end
  end

  defp poll_ms(settings) do
    case Keyword.get(settings, :elia_poll_ms) do
      ms when is_integer(ms) and ms > 0 -> ms
      _none -> @default_poll_ms
    end
  end
end
