defmodule VoiceAssistantWeb.PageController do
  use VoiceAssistantWeb, :controller

  alias VoiceAssistant.Lab

  def home(conn, _params) do
    render(conn, :home, call_log_lines: log_lines(), lab_pages: Lab.pages())
  end

  # The page keeps the call's log to this many lines (LOG-6); the number is
  # configuration, so it is handed to the client rather than written into it.
  defp log_lines do
    :voice_assistant |> Application.get_env(:voice, []) |> Keyword.get(:call_log_lines, 500)
  end
end
