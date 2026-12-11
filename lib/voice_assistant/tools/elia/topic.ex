defmodule VoiceAssistant.Tools.Elia.Topic do
  @moduledoc """
  `start_elia_topic`: a sentence for Elia that begins a new topic
  (`specs/elia.md`, ELIA-15, ELIA-16).

  It posts with no chat named, which starts an operator chat (EAPI-4), and makes
  that chat the session's topic before it answers the operator's reply as
  `ask_elia` answers one (ELIA-16). The chat that was the topic is left as it is:
  not stopped, not marked done, not sent to — a caller turning to something else
  is not a reason to end what Elia is doing.

  It is asynchronous for the reason `ask_elia` is (ASYNC-1), and shares its post
  and read (`VoiceAssistant.Tools.Elia`).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Tools.Elia

  @impl true
  def capability, do: Elia.capability()

  # ASYNC-1: the post answers at once, and Elia's own reply comes later.
  @impl true
  def async?, do: true

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "start_elia_topic",
        "description" =>
          "Start a new topic with Elia, the coding agent on this machine: a fresh " <>
            "conversation, with no thread from the one you are on. Use it when the " <>
            "user turns to something new — another project, another job, a question " <>
            "that is not about what Elia is doing — and ask_elia when they follow up " <>
            "on what Elia is already doing. Elia works in the background: this answers " <>
            "at once that Elia is on it, and Elia's answer comes later as a background " <>
            "result. Say what you want in plain language, the way you would say it out " <>
            "loud.",
        "parameters" => Elia.parameters()
      }
    }
  end

  @impl true
  def run(arguments, settings), do: Elia.run("start_elia_topic", arguments, settings)
end
