defmodule VoiceAssistant.TestTool do
  @moduledoc false
  # A tool the tests drive (TOOL-3, TOOL-5, TOOL-8). What it answers and who it
  # tells are its settings, so one module covers a tool that answers, one that
  # never does and one that fails — the shapes a tool has, with no shell and no
  # jail to run in (HARNESS-5).
  #
  # - `:notify` — a pid to send `{:tool_run, %{name: name, arguments: arguments,
  #   pid: self()}}` to, so a test can see that a tool ran — or that it did not
  # - `:reply` — what it answers (default "the tool's answer")
  # - `:never` — it is never answered, so the turn's deadline has to cut it off
  # - `:hold` — it answers only when the test sends the process `:go`, so a test
  #   has the moment in the turn between two clauses to do something else
  #   (VOICE-2)
  # - `:error` — it fails with this reason instead of answering

  @behaviour VoiceAssistant.Tools

  @impl true
  def capability, do: "test:tool"

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "test_tool",
        "description" => "A tool the tests drive.",
        "parameters" => %{"type" => "object", "properties" => %{}}
      }
    }
  end

  @impl true
  def run(arguments, settings) do
    if is_pid(settings[:notify]) do
      send(
        settings[:notify],
        {:tool_run, %{name: "test_tool", arguments: arguments, pid: self()}}
      )
    end

    cond do
      Keyword.has_key?(settings, :never) ->
        block_forever()

      Keyword.has_key?(settings, :hold) ->
        hold(Keyword.get(settings, :reply, "the tool's answer"))

      Keyword.has_key?(settings, :error) ->
        {:error, Keyword.get(settings, :error)}

      true ->
        {:ok, Keyword.get(settings, :reply, "the tool's answer")}
    end
  end

  # A tool that answers when the test lets it: the turn waits in the middle of
  # its reply, which is where a voice is switched (VOICE-2).
  defp hold(reply) do
    receive do
      :go -> {:ok, reply}
    after
      5_000 -> {:ok, reply}
    end
  end

  # A tool that is never answered: what the deadline of TOOL-5 has to cut off.
  defp block_forever do
    receive do
      :never_comes -> :ok
    end
  end
end
