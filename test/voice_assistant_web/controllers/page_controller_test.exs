defmodule VoiceAssistantWeb.PageControllerTest do
  use VoiceAssistantWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Enable microphone"
  end
end
