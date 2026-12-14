defmodule VoiceAssistantWeb.PageControllerTest do
  use VoiceAssistantWeb.ConnCase

  alias VoiceAssistant.{Recording, Session}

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

  # The events a call's record holds (REC-6), written as its own process writes
  # them: one NDJSON line per event, with the wall-clock time it happened.
  defp record(id, call, events) do
    dir = Recording.dir(id, call)
    File.mkdir_p!(dir)

    body =
      Enum.map_join(events, fn {ms, at, source, kind, text} ->
        line =
          Session.line(call, ms, kind, %{"at" => at, "source" => source, "text" => text})

        [Jason.encode!(line), "\n"]
      end)

    File.write!(Path.join(dir, "events.ndjson"), body)
  end

  # A line appended to a record that already holds some, in the order the call
  # wrote them (REC-6).
  defp append_record(id, call, events) do
    dir = Recording.dir(id, call)
    File.mkdir_p!(dir)

    body =
      Enum.map_join(events, fn {ms, at, source, kind, text} ->
        line = Session.line(call, ms, kind, %{"at" => at, "source" => source, "text" => text})
        [Jason.encode!(line), "\n"]
      end)

    File.write!(Path.join(dir, "events.ndjson"), body, [:append])
  end

  # A request, as the record keeps it (REC-9, REC-17): the messages the model was
  # asked with, with the provider, the model and the tools it offered.
  defp request(id, call, {ms, at, source}, figures) do
    dir = Recording.dir(id, call)
    File.mkdir_p!(dir)

    line =
      Session.line(call, ms, "request", %{
        "at" => at,
        "source" => source,
        "text" => "request, #{length(figures["messages"] || [])} messages",
        "figures" => figures
      })

    File.write!(Path.join(dir, "events.ndjson"), [Jason.encode!(line), "\n"], [:append])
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

      # There is no pane of the call's own lines to sit above any more: a line is
      # shown in the turn it happened in (LOG-5).
      refute html =~ ~s(id="call-log")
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

  # LOG-5, LOG-7, VIEW-5, VIEW-6: the page's conversation is where a call's lines
  # are shown — folded away in the block of their turn — so there is one
  # conversation, a switch that opens every block, and no pane of raw lines.
  test "GET / shows the conversation and no pane of its own (LOG-5, LOG-7, VIEW-6)", %{
    conn: conn
  } do
    html = html_response(get(conn, ~p"/"), 200)

    assert html =~ "Enable microphone"
    assert html =~ ~s(id="call-transcript")
    assert html =~ ~s(id="call-fold-all")
    assert html =~ ~s(data-lines="500")
    assert html =~ ~s(id="call-live")
    refute html =~ ~s(id="call-log")
  end

  # VIEW-1, VIEW-4, VIEW-5, VIEW-8, VIEW-9, VIEW-10: a session's page shows its
  # turns as blocks, each with the reasoning the model gave for it and the events
  # of the call while it was the turn, read back from the transcript and the
  # call's record — and what the call did before its first turn and from its end
  # is the call's own block above and below them.
  test "a session's page shows its turns with their reasoning and events (VIEW-1, VIEW-4, VIEW-5, VIEW-8, VIEW-9, VIEW-10)",
       %{conn: conn} do
    id = Session.begin()
    call = "call-1"

    Session.append(
      id,
      Session.line(call, 200, "final", %{
        "at" => "2050-02-01T12:34:00.200Z",
        "transcript" => "how tall is the Eiffel Tower"
      })
    )

    Session.append(
      id,
      Session.line(call, 240, "reasoning", %{
        "at" => "2050-02-01T12:34:00.240Z",
        "text" => "the tower is 330 m"
      })
    )

    Session.append(
      id,
      Session.line(call, 260, "reply", %{
        "at" => "2050-02-01T12:34:00.260Z",
        "text" => "It is 330 m."
      })
    )

    record(id, call, [
      {0, "2050-02-01T12:34:00.000Z", "call", "call_start", "the call started"},
      {220, "2050-02-01T12:34:00.220Z", "stt", "stt", "final from the recogniser"},
      {270, "2050-02-01T12:34:00.270Z", "tts", "tts", "spoken the reply"},
      {400, "2050-02-01T12:34:00.400Z", "call", "call_end", "idle timeout"}
    ])

    html = html_response(get(conn, ~p"/sessions/#{id}"), 200)

    # One block per turn, with what was said and what answered it as it was said
    # (VIEW-1, VIEW-8).
    assert html =~ ~r/you:<\/span>\s*how tall is the Eiffel Tower\s*<\/p>/
    assert html =~ ~r/assistant:<\/span>\s*It is 330 m\.\s*<\/p>/

    # The reasoning of that turn, folded away and saying what it holds (VIEW-2
    # through VIEW-5).
    assert html =~ ~s(data-block="reasoning")
    assert html =~ "reasoning · 18 characters"
    assert html =~ "the tower is 330 m"

    # The call's own events: the one before the turn is the call's block above it
    # (VIEW-4), and the two while it was the turn are the turn's block.
    assert html =~ "call start · 1"
    assert html =~ "events · 2"
    assert html =~ "final from the recogniser"
    assert html =~ "spoken the reply"

    # And the call's end is the block below the turn, not the turn's own (VIEW-4).
    assert html =~ "call end · 1"
    assert html =~ "idle timeout"

    {start_at, _} = :binary.match(html, "call start · 1")
    {turn_at, _} = :binary.match(html, ~s(data-turn="1"))
    {end_at, _} = :binary.match(html, "call end · 1")
    assert start_at < turn_at
    assert turn_at < end_at
  end

  # VIEW-13, VIEW-14, VIEW-15, VIEW-17: the requests a turn's model was asked
  # with are a block of their own, folded away, each showing every message it
  # carried in the order it carried them and the provider, the model and the
  # tools it offered; and a request the call made outside a turn is in the call's
  # own block.
  test "a session's page shows the requests the model was asked with (VIEW-13, VIEW-14, VIEW-15, VIEW-17)",
       %{conn: conn} do
    id = Session.begin()
    call = "call-a"
    at = "2050-04-01T12:00:00.000Z"

    Session.append(
      id,
      Session.line(call, 0, "final", %{"at" => at, "transcript" => "what time is it"})
    )

    Session.append(
      id,
      Session.line(call, 900, "reply", %{"at" => at, "text" => "Nearly noon."})
    )

    record(id, call, [{0, at, "call", "call_start", "the call started"}])

    request(id, call, {120, at, "llm"}, %{
      "provider" => "VoiceAssistant.Chat.LLM.Groq",
      "model" => "llama-3.1-8b",
      "tools" => [%{"function" => %{"name" => "clock"}}],
      "messages" => [
        %{"role" => "system", "content" => "You are a voice assistant."},
        %{"role" => "user", "content" => "what time is it"},
        %{
          "role" => "assistant",
          "content" => nil,
          "tool_calls" => [
            %{"id" => "call_1", "function" => %{"name" => "clock", "arguments" => "{}"}}
          ]
        },
        %{"role" => "tool", "tool_call_id" => "call_1", "content" => "12:00"}
      ]
    })

    append_record(id, call, [{900, at, "call", "call_end", "idle timeout"}])

    # A request the call made outside a turn — after the call's end, so that it
    # is the call's own block and no turn's (VIEW-4): the orchestrator's (ORC-12,
    # VIEW-17), whose record kept no messages before it kept any.
    request(id, call, {1_000, "2050-04-01T12:00:01.000Z", "orchestrator"}, %{"pending" => 0})

    html = html_response(get(conn, ~p"/sessions/#{id}"), 200)

    # VIEW-13, VIEW-15: the turn's requests are a block of its own, saying how
    # many it holds and folded away like the rest.
    assert html =~ ~s(data-block="requests")
    assert html =~ "requests · 1"

    # VIEW-14: every message, in the order it carried them, with the role of
    # each and what it carried.
    assert html =~ "You are a voice assistant."
    assert html =~ "what time is it"
    assert html =~ ~s(data-message="system")
    assert html =~ ~s(data-message="user")
    assert html =~ ~s(data-message="assistant")
    assert html =~ ~s(data-message="tool")
    assert html =~ "clock({})"
    assert html =~ "call_1"
    assert html =~ "12:00"

    # VIEW-14, REC-17: what answered the request, beside what it asked.
    assert html =~ "VoiceAssistant.Chat.LLM.Groq"
    assert html =~ "llama-3.1-8b"
    assert html =~ "1 tools"

    {system_at, _} = :binary.match(html, ~s(data-message="system"))
    {tool_at, _} = :binary.match(html, ~s(data-message="tool"))
    assert system_at < tool_at

    # VIEW-17: the request the call made outside a turn is the call's own block,
    # below the turn (VIEW-4), and not the turn's.
    {turn_at, _} = :binary.match(html, ~s(data-turn="1"))
    {outside_at, _} = :binary.match(html, "call end · 1 requests")
    assert turn_at < outside_at
    assert html =~ ~s(data-request="1")
  end

  # VIEW-10: a session whose calls left no record — recording off, or a call that
  # never wrote one — is shown as its turns, with no events block at all.
  test "a session with no record is shown without events (VIEW-10)", %{conn: conn} do
    id = session("an unrecorded conversation", "2050-03-01T00:00:00.000Z")

    html = html_response(get(conn, ~p"/sessions/#{id}"), 200)

    assert html =~ "an unrecorded conversation"
    refute html =~ ~s(data-block="events")
  end

  # VIEW-3, VIEW-11: the page keeps a call's lines to the number configuration
  # gives it, and hands that number to the client rather than writing it in.
  test "the page keeps the conversation's lines to the configured number (VIEW-11)", %{
    conn: conn
  } do
    html = html_response(get(conn, ~p"/"), 200)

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
    assert html =~ ~s(data-turn="1")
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
