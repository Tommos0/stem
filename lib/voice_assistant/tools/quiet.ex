defmodule VoiceAssistant.Tools.Quiet do
  @moduledoc """
  Silence mode, as a tool the model can call (ASYNC-13).

  A caller who says "be quiet" in words the configured quiet phrases do not
  cover is still asking for quiet, and the model is what understands that. So
  the model may turn silence mode on for the call it runs in — and only on:
  silence is lifted by the user's own next turn and never by the model
  (ASYNC-11, ASYNC-12). What silence mode does is the call's to enforce, not
  this tool's: the call writes no reply audio while it is on and stops a reply
  that is being spoken (ASYNC-10).

  It touches nothing outside the call it runs for, so `voice:quiet` is a narrow
  grant (TOOL-4).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Call

  @impl true
  def capability, do: "voice:quiet"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "quiet",
        "description" =>
          "Stop speaking and stay silent until the user speaks to you again. Use it " <>
            "when the user asks you to be quiet, to stop talking or to leave them be. " <>
            "Background results are kept and told when the user speaks again.",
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
    case Keyword.get(settings, :call) do
      nil ->
        {:error, :no_call}

      call ->
        :ok = Call.quiet(call)

        {:ok,
         "Silence mode is on: nothing more is spoken until the user speaks again. " <>
           "Do not say anything more now."}
    end
  end
end
