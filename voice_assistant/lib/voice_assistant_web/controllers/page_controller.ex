defmodule VoiceAssistantWeb.PageController do
  use VoiceAssistantWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
