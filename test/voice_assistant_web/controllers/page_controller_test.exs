defmodule VoiceAssistantWeb.PageControllerTest do
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.Session

  # A session with something said in it, as a call would have left it. `at` is
  # pinned rather than taken from the clock, so which session is the one last
  # used is a test's own choice rather than a race between two tests run at once
  # (SESS-13).
  defp session(said, at) do
    id = Session.begin()

    Session.append(id, Session.line("call-a", 0, "final", %{"at" => at, "transcript" => said}))

    Session.append(
      id,
      Session.line("call-a", 1, "reply", %{"at" => at, "text" => "It is sunny."})
    )

    id
  end

  # SESS-17, SESS-20: both call pages carry the text box a message is typed in,
  # directly under the microphone — above what the session has said and this
  # call's conversation — so a message can be typed with the microphone off.
  test "the call panel carries the text box under the microphone (SESS-17, SESS-20)", %{
    conn: conn
  } do
    session = Session.begin()

    pages = [
      html_response(get(conn, ~p"/"), 200),
      html_response(get(conn, ~p"/sessions/#{session}"), 200)
    ]

    for html <- pages do
      assert html =~ ~s(id="call-form")
      assert html =~ ~s(id="call-text")
      assert html =~ ~s(id="call-send")
      assert html =~ "Enable microphone"

      # The microphone comes first and the text box directly under it (SESS-20).
      {mic_at, _} = :binary.match(html, ~s(id="call-mic"))
      {text_at, _} = :binary.match(html, ~s(id="call-text"))
      {transcript_at, _} = :binary.match(html, ~s(id="call-transcript"))

      assert mic_at < text_at
      assert text_at < transcript_at
      refute binary_part(html, mic_at, text_at - mic_at) =~ ~s(id="call-log")
    end
  end

  # SESS-18, SESS-19: the main page opens with the button that begins a new
  # session and the call panel — the microphone, the text box and the transcript
  # — and lists the sessions below it, with no heading and no introductory
  # paragraph above either.
  test "the main page opens with the new session button and the call panel (SESS-18, SESS-19)", %{
    conn: conn
  } do
    html = html_response(get(conn, ~p"/"), 200)

    {button_at, _} = :binary.match(html, ~s(id="new-session"))
    {panel_at, _} = :binary.match(html, ~s(id="call"))
    {sessions_at, _} = :binary.match(html, ~s(id="sessions"))
    assert button_at < panel_at
    assert panel_at < sessions_at
    assert html =~ ~s(action="/sessions")
    assert html =~ "New session"

    # What the panel is made of is above the list too (SESS-18).
    {mic_at, _} = :binary.match(html, ~s(id="call-mic"))
    {text_at, _} = :binary.match(html, ~s(id="call-text"))
    {transcript_at, _} = :binary.match(html, ~s(id="call-transcript"))
    assert mic_at < sessions_at
    assert text_at < sessions_at
    assert transcript_at < sessions_at

    # Above the button there is no heading and nothing to read (SESS-19).
    refute html =~ "<h1"
    {container_at, _} = :binary.match(html, ~s(class="mx-auto max-w-2xl"))
    above = binary_part(html, container_at, button_at - container_at)
    refute above =~ "<p"
    refute above =~ "<h1"
  end

  test "GET / shows the call panel and the log pane (LOG-5, LOG-7)", %{conn: conn} do
    html = html_response(get(conn, ~p"/"), 200)

    assert html =~ "Enable microphone"
    assert html =~ ~s(id="call-log")
    assert html =~ ~s(id="call-transcript")
    assert html =~ ~s(data-lines="500")
  end

  # SESS-12, SESS-13: the main page shows the session last used — its transcript
  # and a call panel for that session — and lists the sessions to continue.
  test "the main page shows the session last used and lists the sessions (SESS-12, SESS-13)", %{
    conn: conn
  } do
    old = session("an older conversation", "2098-01-01T00:00:00.000Z")
    latest = session("the latest conversation", "2099-12-31T23:59:00.000Z")

    html = html_response(get(conn, ~p"/"), 200)

    # The sessions live in one directory shared by the whole run, so a date in
    # the far future is what makes this session the one last used whatever else
    # is running beside it (SESS-13).
    assert hd(Session.list()).id == latest

    assert html =~ ~s(id="session-list")
    assert html =~ ~s(href="/sessions/#{old}")
    assert html =~ ~s(href="/sessions/#{latest}")

    # The panel is the one last used, so arriving here and enabling the
    # microphone continues it (SESS-12).
    assert html =~ ~s(data-session="#{latest}")
    assert html =~ "Earlier in this session"
    assert html =~ "the latest conversation"
    assert html =~ "It is sunny."
  end

  # SESS-12: a page with nothing in it yet is still a call panel, and says so.
  test "the main page has a call panel even with no sessions (SESS-12)", %{conn: conn} do
    html = html_response(get(conn, ~p"/"), 200)

    assert html =~ ~s(id="call")
    assert html =~ "Enable microphone"
  end

  # SESS-15: the main page starts a new session, and what it begins is shown as
  # a session of its own (a write, so it is a POST and a redirect).
  test "the main page starts a new session (SESS-15)" do
    conn =
      build_conn()
      |> post(~p"/sessions", %{"_csrf_token" => Plug.CSRFProtection.get_csrf_token()})

    assert %{status: 303} = conn
    assert [location] = get_resp_header(conn, "location")
    assert "/sessions/" <> id = location

    assert Session.exists?(id)
    assert Session.read(id) == []

    # And it is the session that page shows, with the panel of its own.
    html = html_response(get(recycle(conn), location), 200)
    assert html =~ ~s(data-session="#{id}")
    assert html =~ "All sessions"
  end

  # SESS-16, SESS-12: a session's page is that session's, with what it said and
  # when it was used.
  test "a session's page is that session (SESS-16, SESS-12)", %{conn: conn} do
    id = session("how tall is the Eiffel Tower", "2050-02-01T12:34:00.000Z")
    other = session("something else entirely", "2050-02-02T00:00:00.000Z")

    html = html_response(get(conn, ~p"/sessions/#{id}"), 200)

    assert html =~ "how tall is the Eiffel Tower"
    assert html =~ "It is sunny."
    assert html =~ ~s(data-session="#{id}")
    assert html =~ Session.transcript_path(id)
    assert html =~ "2050-02-01 12:34"
    assert html =~ ~s(href="/sessions/#{other}")
  end

  test "a session that is not there is refused (SESS-16)", %{conn: conn} do
    assert conn |> get(~p"/sessions/no-such-session") |> response(404) =~ "no such session"

    # An id that is not one — a path — is not a session's page either.
    assert conn |> get(~p"/sessions/..%2Fetc") |> response(404) =~ "no such session"
  end
end
