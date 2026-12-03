defmodule VoiceAssistant.TestAsyncTool do
  @moduledoc false
  # An asynchronous tool the tests drive (ASYNC-1 to ASYNC-4, ASYNC-14): it
  # declares itself asynchronous, so its call starts a background task under
  # the call rather than running in the turn. What it answers and who it tells
  # are its settings, as for `VoiceAssistant.TestTool` (HARNESS-5).
  #
  # - `:notify` — a pid to send `{:tool_run, %{name: "test_task", arguments:
  #   arguments, pid: self()}}` to, so a test holds the task's process
  # - `:reply` — what it answers (default "the task's answer")
  # - `:hold` — it answers only when the test sends the process `:go`, or
  #   `{:go, reply}` to answer `reply` instead
  # - `:never` — it never answers, so the task deadline has to stop it
  # - `:error` — it fails with this reason instead of answering

  @behaviour VoiceAssistant.Tools

  @impl true
  def capability, do: "test:task"

  @impl true
  def async?, do: true

  @impl true
  def schema do
    %{
      "type" => "function",
      "function" => %{
        "name" => "test_task",
        "description" => "A background task the tests drive.",
        "parameters" => %{"type" => "object", "properties" => %{}}
      }
    }
  end

  @impl true
  def run(arguments, settings) do
    if is_pid(settings[:notify]) do
      send(
        settings[:notify],
        {:tool_run, %{name: "test_task", arguments: arguments, pid: self()}}
      )
    end

    reply = Keyword.get(settings, :reply, "the task's answer")

    cond do
      Keyword.has_key?(settings, :never) -> receive(do: (:never_comes -> {:ok, reply}))
      Keyword.has_key?(settings, :hold) -> hold(reply)
      Keyword.has_key?(settings, :error) -> {:error, Keyword.get(settings, :error)}
      true -> {:ok, reply}
    end
  end

  defp hold(reply) do
    receive do
      :go -> {:ok, reply}
      {:go, given} -> {:ok, given}
    end
  end
end
