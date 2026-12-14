defmodule VoiceAssistant.Tools.Hearing do
  @moduledoc """
  The call's own hearing, as a tool (HEAR-8, HEAR-9).

  A call hears with the speech-to-text stage it was started with, and this is how
  the model changes it while the call runs: the user says the recogniser does not
  keep up, or that they are speaking Dutch, and the model names the recogniser it
  wants instead (`specs/hearing.md`). What it may name is what configuration
  offers for speech to text (LAB-7), so the tool carries no list of its own — and
  a provider that could not transcribe now is refused rather than taken (HEAR-6),
  which is why the call is asked for the change and not told it.

  What it answers is a sentence: what the call hears with now, or why it did not
  change. A refusal is not a tool that failed — it is something the assistant
  says (HEAR-9), and the call goes on hearing with the provider it had — so it
  comes back as the tool's answer and the model tells the user in its own words.
  What it needs of the call is the call's own process, which the grant carries
  beside the tools (`VoiceAssistant.Call.choose_hearing/2`).
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Call

  @impl true
  def capability, do: "hearing:choose"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "choose_hearing",
        "description" =>
          "Transcribe the rest of this call with another speech-to-text recogniser, " <>
            "from the next utterance on. Name the vendor configuration offers and its " <>
            "model. The utterance being transcribed when you ask finishes with the " <>
            "recogniser before it. Answers what the call hears with now, or why it " <>
            "did not change — say what it answered.",
        "parameters" => %{
          "type" => "object",
          "properties" => %{
            "vendor" => %{
              "type" => "string",
              "description" => "The speech-to-text vendor's name, as the stage lab lists it."
            },
            "model" => %{
              "type" => "string",
              "description" => "The vendor's model to transcribe with."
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
        case Call.choose_hearing(call, arguments) do
          {:ok, text} -> {:ok, text}
          {:error, message} -> {:ok, "What this call hears with did not change: #{message}"}
        end
    end
  end
end
