defmodule VoiceAssistant.Tools.Voice do
  @moduledoc """
  The call's own voice, as a tool (VOICE-6 to VOICE-8).

  A call speaks with the synthesis stage it was started with, and this is how the
  model changes it while the call runs: the user says the voice is too fast, or
  that they would rather hear Dutch, and the model names the voice it wants
  instead (`specs/voice-switch.md`). What it may name is what configuration
  offers for synthesis (LAB-7), so the tool carries no list of its own — and a
  vendor the machine cannot reach is refused rather than taken (VOICE-4), which
  is why the call is asked for the change and not told it.

  What it answers is a sentence: the voice the call now speaks with, or why it
  did not change. A refusal is not a tool that failed — it is something the
  assistant says (VOICE-7), and the call goes on speaking with the voice it had
  — so it comes back as the tool's answer and the model tells the user in its own
  words. What it needs of the call is the call's own process, which the grant
  carries beside the tools (`VoiceAssistant.Call.choose_voice/2`).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Call

  @impl true
  def capability, do: "voice:choose"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "choose_voice",
        "description" =>
          "Speak the rest of this call with another voice, from the next sentence " <>
            "on. Name the vendor configuration offers for the voice, its model and " <>
            "the voice to speak with; for a local voice the model and the voice are " <>
            "the same name. The sentence being spoken when you ask finishes in the " <>
            "voice before it. Answers the voice the call now speaks with, or why it " <>
            "did not change — say what it answered.",
        "parameters" => %{
          "type" => "object",
          "properties" => %{
            "vendor" => %{
              "type" => "string",
              "description" => "The synthesis vendor's name, as the stage lab lists it."
            },
            "model" => %{
              "type" => "string",
              "description" => "The vendor's model to speak with."
            },
            "voice" => %{
              "type" => "string",
              "description" =>
                "The voice to speak with, when the vendor's model offers more than one."
            }
          },
          "required" => ["vendor", "model"],
          "additionalProperties" => false
        }
      }
    }
  end

  @impl true
  def run(arguments, settings) do
    case Keyword.get(settings, :call) do
      nil ->
        {:error, :no_call}

      call ->
        case Call.choose_voice(call, arguments) do
          {:ok, text} -> {:ok, text}
          {:error, message} -> {:ok, "The voice did not change: #{message}"}
        end
    end
  end
end
