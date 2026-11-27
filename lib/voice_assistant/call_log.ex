defmodule VoiceAssistant.CallLog do
  @moduledoc """
  One line of a call's log (`specs/call-log.md`, LOG-2).

  A line is the time since the call started, the source of its event, a kind, a
  text and the figures that event is about: the page shows it as one line and
  the socket sends it as one control message, so what a caller composes here is
  all a line can hold. The two conversions every caller would otherwise repeat
  live here — a frame's level as a short decimal (LOG-3), and an arbitrary text,
  a transcript say, as a single line.
  """

  # A transcript can be a paragraph, and a log line is one line the page can
  # scroll past; the head of it is what tells a reader what arrived.
  @max_text 160

  @type line :: %{
          at: non_neg_integer(),
          source: String.t(),
          kind: String.t(),
          text: String.t(),
          figures: map()
        }

  @doc """
  A line, stamped with the time since the call started, in milliseconds (LOG-2),
  carrying the source of its event (LOG-8) and the figures that event is about
  (LOG-9).
  """
  @spec line(integer(), String.t(), atom() | String.t(), String.t(), map()) :: line()
  def line(started_at, source, kind, text, figures \\ %{}) do
    %{
      at: max(System.monotonic_time(:millisecond) - started_at, 0),
      source: one_line(source),
      kind: kind |> to_string() |> one_line(),
      text: one_line(text),
      figures: figures(figures)
    }
  end

  @doc "A frame's level as a log line writes it: three decimals, 0.0 to 1.0."
  @spec level(number()) :: String.t()
  def level(level) when is_number(level),
    do: :erlang.float_to_binary(level / 1, decimals: 3)

  # The figures of an event, as a page reads them (LOG-9): a number stays a
  # number, so a page plots it rather than parses it; a string is one line like
  # the text is; anything else — a map, a list, a tuple, a pid — is inspected
  # into a string, which is all a JSON message can carry; and a `nil` is dropped
  # rather than kept, because it is a figure the event did not have.
  defp figures(figures) do
    for {key, value} <- figures, value != nil, into: %{}, do: {to_string(key), figure(value)}
  end

  defp figure(value) when is_number(value), do: value
  defp figure(value) when is_binary(value), do: one_line(value)
  defp figure(value), do: value |> inspect() |> one_line()

  defp one_line(text) do
    text = text |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim()

    if String.length(text) > @max_text,
      do: String.slice(text, 0, @max_text) <> "…",
      else: text
  end
end
