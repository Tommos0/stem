defmodule VoiceAssistant.Tools.Hearings do
  @moduledoc """
  What a call may hear with, as a tool (HEAR-15 to HEAR-18).

  A switch names a vendor and a model (`VoiceAssistant.Tools.Hearing`), and this
  is how the model finds out what it may name instead of guessing one out of a
  conversation: the vendors and models configuration offers for speech to text
  (LAB-7), and the one this call hears with now, so that "another recogniser" has
  something to be another than (`specs/hearing.md`).

  What it lists is what a switch accepts and no more (HEAR-16), because both read
  the same configuration. It is a list of choices and not a promise: asking a
  provider whether it answers costs a key or a request, and the switch that tries
  one is where that is settled (HEAR-6) — so nothing is opened here (HEAR-18), and
  what the list says is what this call's own state and configuration say.
  """

  @behaviour VoiceAssistant.Tools

  alias VoiceAssistant.Call

  # The grant is the switch's own: being able to see what a call may hear with and
  # being able to point it at one of them are the same authority (HEAR-17), and
  # two grants would only offer a call a list it could not act on.
  @impl true
  def capability, do: "hearing:choose"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "list_hearings",
        "description" =>
          "The recognisers this call may hear with: the speech-to-text vendor and " <>
            "model it uses now, and every vendor and model this machine offers for " <>
            "speech to text. Call it before choose_hearing, so the recogniser you " <>
            "name is one that is there. A listed provider the machine cannot reach " <>
            "is refused when it is chosen.",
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
        # A call with no speech-to-text stage has nothing to list (HEAR-17): that is
        # an answer too, and the assistant says it rather than the turn failing.
        case Call.list_hearings(call) do
          {:ok, text} -> {:ok, text}
          {:error, message} -> {:ok, "There is nothing to hear with: #{message}."}
        end
    end
  end
end
