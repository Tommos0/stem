defmodule VoiceAssistantWeb.PageControllerTest do
  use VoiceAssistantWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)
    assert html =~ "Voice Assistant"
    assert html =~ "/assets/js/app.js"
  end
end
