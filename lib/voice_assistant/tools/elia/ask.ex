defmodule VoiceAssistant.Tools.Elia.Ask do
  @moduledoc """
  `ask_elia`: a sentence for Elia, in the topic the session is on (`specs/elia.md`,
  ELIA-1 to ELIA-14).

  It continues the session's active topic — the operator chat its earlier asks
  went to — and posts with no chat named when the session has none, which starts
  one and makes it the topic (ELIA-12, ELIA-13). So asking again is the same
  operator being asked, and the caller's follow-up reaches the conversation the
  first ask began.

  It is the slow tool LAT-5's filler was written for and never had: Elia's turn
  is minutes where the clock answers at once, so it is asynchronous (ASYNC-1).
  Its call starts a background task the call owns, the model is told at once
  that Elia is on it, and Elia's reply is presented when the call is free
  (`VoiceAssistant.Tools.Elia`).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Tools.Elia

  @impl true
  def capability, do: Elia.capability()

  # ASYNC-1: Elia's turn outlasts any turn of a call, so its call runs in the
  # background and its reply is presented when it comes.
  @impl true
  def async?, do: true

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "ask_elia",
        "description" =>
          "Ask Elia, the coding agent on this machine, to do something or to say " <>
            "how it is getting on, in the topic you are already on with it. Elia works " <>
            "in the background: this answers at once that Elia is on it, and Elia's " <>
            "answer comes later as a background result. Say what you want in plain " <>
            "language, the way you would say it out loud. Ask again with this tool to " <>
            "hear how a task is going, and to answer Elia when it is waiting for you. " <>
            "When the user turns to something else entirely, start a new topic with " <>
            "start_elia_topic instead.",
        "parameters" => Elia.parameters()
      }
    }
  end

  @impl true
  def run(arguments, settings), do: Elia.run("ask_elia", arguments, settings)
end
