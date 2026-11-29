defmodule VoiceAssistantWeb.PageHTML do
  @moduledoc """
  This module contains pages rendered by PageController.

  See the `page_html` directory for all templates available.
  """
  use VoiceAssistantWeb, :html

  embed_templates "page_html/*"

  @doc """
  What a session is called in a list or a heading (SESS-14): the first thing
  said in it, and a session nothing has been said in yet has no name to show.
  """
  def session_name(%{title: title}) when is_binary(title) and title != "", do: title
  def session_name(_session), do: "(nothing said yet)"

  @doc "When something happened, as a page says it (SESS-13)."
  def when_text(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M UTC")
  def when_text(_at), do: "unknown"
end
