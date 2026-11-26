defmodule VoiceAssistant.Tools.Clock do
  @moduledoc """
  The first tool: it reads the clock (TOOL-1).

  It touches nothing outside the process — no file, no network, no shell — so it
  needs no jail and no priority of its own (TOOL-6), and it answers at once, so
  a turn that asks it needs no spoken filler (LAT-5).

  What it answers is a sentence a voice can say: the time as a person reads it,
  not a timestamp. It is short on purpose — a tool's result is the model's whole
  view of what happened, and a machine-readable dump would be read out as one.
  """

  @behaviour VoiceAssistant.Tools

  @impl true
  def capability, do: "clock:read"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "get_time",
        "description" => "The current local time, as a clock shows it.",
        "parameters" => %{
          "type" => "object",
          "properties" => %{},
          "additionalProperties" => false
        }
      }
    }
  end

  @impl true
  def run(_arguments, _settings), do: {:ok, "It is #{time()}."}

  # The machine's own wall clock, read as a person would say it: 4:32 PM.
  defp time do
    :calendar.local_time()
    |> elem(1)
    |> Time.from_erl!()
    |> Calendar.strftime("%-I:%M %p")
  end
end
