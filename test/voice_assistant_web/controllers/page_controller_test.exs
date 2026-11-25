defmodule VoiceAssistantWeb.PageControllerTest do
  use VoiceAssistantWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Enable microphone"
  end

  # LOG-5, LOG-7: the call's log is a pane of its own, beside the transcript's.
  test "the page carries a log pane of its own (LOG-5, LOG-7)", %{conn: conn} do
    html = html_response(get(conn, ~p"/"), 200)

    assert html =~ ~s(id="call-log")
    assert html =~ ~s(id="call-transcript")
    assert html =~ ~s(data-lines="500")
  end
end
