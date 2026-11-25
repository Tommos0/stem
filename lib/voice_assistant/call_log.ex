defmodule VoiceAssistant.CallLog do
  @moduledoc """
  One line of a call's log (`specs/call-log.md`, LOG-2).

  A line is the time since the call started, a kind and a text: the page shows
  it as one line and the socket sends it as one control message, so what a
  caller composes here is all a line can hold. The two conversions every caller
  would otherwise repeat live here — a frame's level as a short decimal
  (LOG-3), and an arbitrary text, a transcript say, as a single line.
  """

  # A transcript can be a paragraph, and a log line is one line the page can
  # scroll past; the head of it is what tells a reader what arrived.
  @max_text 160

  @type line :: %{at: non_neg_integer(), kind: String.t(), text: String.t()}

  @doc """
  A line, stamped with the time since the call started, in milliseconds
  (LOG-2).
  """
  @spec line(integer(), atom() | String.t(), String.t()) :: line()
  def line(started_at, kind, text) do
    %{
      at: max(System.monotonic_time(:millisecond) - started_at, 0),
      kind: kind |> to_string() |> one_line(),
      text: one_line(text)
    }
  end

  @doc "A frame's level as a log line writes it: three decimals, 0.0 to 1.0."
  @spec level(number()) :: String.t()
  def level(level) when is_number(level),
    do: :erlang.float_to_binary(level / 1, decimals: 3)

  defp one_line(text) do
    text = text |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim()

    if String.length(text) > @max_text,
      do: String.slice(text, 0, @max_text) <> "…",
      else: text
  end
end
