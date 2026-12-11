defmodule VoiceAssistantWeb.PageController do
  use VoiceAssistantWeb, :controller

  alias VoiceAssistant.{Conversation, Lab, Session}

  @doc """
  The main page (SESS-12, SESS-13, SESS-15): the sessions to continue, newest
  use first, and the call panel of the one last used — so arriving here and
  enabling the microphone continues that conversation rather than starting a new
  one. A session is begun from here, and a call started after that is its first.
  """
  def home(conn, _params) do
    sessions = Session.list()

    render(conn, :home, page(sessions, List.first(sessions), Lab.pages()))
  end

  @doc """
  A session's own page (SESS-16), named by its id: the call panel for that
  session, whatever its last use. A session that is not there is refused rather
  than shown as an empty one.
  """
  def session(conn, %{"id" => id}) do
    sessions = Session.list()

    case Enum.find(sessions, &(&1.id == id)) do
      nil ->
        conn
        |> put_status(:not_found)
        |> text("no such session: #{id}")

      session ->
        render(conn, :session, page(sessions, session, []))
    end
  end

  @doc """
  Begins a session (SESS-15). It is a write, so it is a POST — a page that is
  merely looked at does not create one — and the session it began is what the
  page it is redirected to shows (SESS-16).
  """
  def new(conn, _params) do
    conn
    |> put_status(:see_other)
    |> redirect(to: ~p"/sessions/#{Session.begin()}")
  end

  defp page(sessions, session, lab_pages) do
    [
      sessions: sessions,
      session: session,
      conversation: conversation(session),
      call_log_lines: log_lines(),
      lab_pages: lab_pages
    ]
  end

  # What the session shown has said so far, as its page shows it (SESS-12,
  # VIEW-9): the turns its transcript holds, with the reasoning the model gave
  # and the events of the call each turn was in, read from that call's record.
  defp conversation(nil), do: []
  defp conversation(session), do: Conversation.read(session.id)

  # The page keeps the call's log to this many lines (LOG-6); the number is
  # configuration, so it is handed to the client rather than written into it.
  defp log_lines do
    :voice_assistant |> Application.get_env(:voice, []) |> Keyword.get(:call_log_lines, 500)
  end
end
