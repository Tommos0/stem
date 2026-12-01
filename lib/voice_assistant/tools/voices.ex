defmodule VoiceAssistant.Tools.Voices do
  @moduledoc """
  The voices a call may speak with, as a tool (VOICE-13 to VOICE-16).

  A switch names a vendor, a model and a voice (`VoiceAssistant.Tools.Voice`), and
  this is how the model finds out what it may name instead of guessing one out of
  a conversation: the vendors, models and voices configuration offers for
  synthesis (LAB-7), and the one this call speaks with now, so that "another
  voice" has something to be another than (`specs/voice-switch.md`).

  What it lists is what a switch accepts and no more (VOICE-14), because both
  read the same configuration. It is a list of choices and not a promise: asking
  a vendor whether it answers costs a request, and the switch that tries one is
  where that is settled (VOICE-4) — so nothing is opened here (VOICE-16), and
  what the list says is what this call's own state and configuration say.
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Call

  # The grant is the switch's own: being able to see what a call may speak with
  # and being able to point it at one of them are the same authority (VOICE-15),
  # and two grants would only offer a call a list it could not act on.
  @impl true
  def capability, do: "voice:choose"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "list_voices",
        "description" =>
          "The voices this call may speak with: the vendor, model and voice it uses " <>
            "now, and every synthesis vendor, model and voice this machine offers. " <>
            "Call it before choose_voice, so the voice you name is one that is " <>
            "there. A listed voice the machine cannot reach is refused when it is " <>
            "chosen.",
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
        # A call with no synthesis stage has nothing to list (VOICE-15): that is an
        # answer too, and the assistant says it rather than the turn failing.
        case Call.list_voices(call) do
          {:ok, text} -> {:ok, text}
          {:error, message} -> {:ok, "There are no voices to list: #{message}."}
        end
    end
  end
end
