defmodule VoiceAssistant.Tools.Elia.Unwatch do
  @moduledoc """
  `stop_watching_elia`: stop following the chat the session asked
  (`specs/monitor.md`, MON-16, MON-17).

  A watch runs until it is stopped, its deadline passes or it fails too often,
  and this is the tool that stops it: the user says they have heard enough, or
  that what Elia is doing no longer interests them, and the model says so here
  rather than leaving a watch to run for its two hours.

  It is synchronous and answers at once — stopping a watch is a call to a
  process of this machine, with no vendor and no Elia in it — and it is offered
  under the capability the other Elia tools need, because what it touches is that
  session's watch and nothing else (ELIA-1).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Tools.Elia
  alias VoiceAssistant.Watch

  @impl true
  def capability, do: Elia.capability()

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "stop_watching_elia",
        "description" =>
          "Stop following the chat you asked Elia in. Use it when the user says they " <>
            "have heard enough, that they do not need updates any more, or that they " <>
            "are no longer interested in what Elia is doing. Nothing is stopped on " <>
            "Elia's side: it carries on with the work, and this only stops the updates " <>
            "about it.",
        "parameters" => %{
          "type" => "object",
          "properties" => %{},
          "additionalProperties" => false
        }
      }
    }
  end

  @impl true
  def run(_arguments, settings) do
    case Watch.stop(Keyword.get(settings, :session)) do
      :stopped ->
        {:ok, "The chat is no longer followed: no more updates about it will come."}

      :none ->
        {:ok, "Nothing was being followed, so there is nothing to stop."}
    end
  end
end
