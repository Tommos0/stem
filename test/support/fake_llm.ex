defmodule VoiceAssistant.FakeLLM do
  @moduledoc false
  # A model provider the tests drive (PROV-2, PROV-4, PROV-9). What to answer is
  # the settings, so one module covers a reply that streams in pieces, one that
  # asks for a tool, one that fails, one that raises and one that never answers
  # — the failure modes a vendor has, without a network (HARNESS-5).
  #
  # - `:deltas` — the pieces of the reply, in order (default `["a reply"]`)
  # - `:reasoning` — what the model reasoned before it answered, in pieces, sent
  #   as `{:reasoning, text}` before the reply's own deltas (PROV-16)
  # - `:then_reasoning` — the same for the request that comes back with a tool's
  #   result
  # - `:tool_call` — a call emitted after the deltas, in the provider's own shape
  # - `:then_deltas` — what the model writes in the request that comes back with
  #   a tool's result, which is where a turn that ran a tool gets its reply
  #   (default: `:deltas`)
  # - `:stop_reason` — what the stream ends with (default `:stop`)
  # - `:error` — the stream ends with this error instead of a stop reason
  # - `:raise` — the request raises this instead of answering (PROV-9)
  # - `:never` — the request is never answered, so the stage has to be stopped
  # - `:notify` — a pid to send `{:fake_llm, {:request, messages, task}}` to,
  #   and `{:fake_llm, {:tools, tools}}` with the schemas the request offered
  #   when it offered any (TOOL-1)
  # - `:orchestrator` — how an orchestrator request is answered
  #   (`specs/orchestrator.md`, ORC). The fake tells it from a turn by its
  #   messages (`VoiceAssistant.Orchestrator.request?/1`, the snapshot as the last
  #   message), and none of the options above applies to it: it is answered at
  #   once, and `:notify` is sent `{:fake_llm, {:orchestrator, messages, task}}`
  #   for it instead of a `:request`, so a test that counts a turn's requests
  #   does not count it. The answer is
  #   - not given — a text that is not a decision, so the call falls back to the
  #     fixed policy (ORC-9), as every test written before ORC expects
  #   - `{:fixture, name}` — the decision checked in as
  #     `test/fixtures/orchestrator/<name>`, written as it is
  #   - a string — that text, written as it is
  #   - a function — of the snapshot, decoded, answering the text
  #   - `{:delay, ms, answer}` — `answer`, after `ms`
  #   - `:never` — no answer at all
  #   - `{:error, reason}` — the request fails

  @behaviour VoiceAssistant.Chat.LLM

  alias VoiceAssistant.Chat.LLM.Stream
  alias VoiceAssistant.{Orchestrator, Providers}

  @decisions Path.expand("../fixtures/orchestrator", __DIR__)

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      api_key: "test-key",
      deltas: ["a reply"],
      stop_reason: :stop,
      timeout_ms: 5_000
    ]
  end

  @impl true
  def open(owner, tag, messages, settings) do
    case Providers.key(:llm, settings) do
      {:ok, key} ->
        settings = Keyword.put(settings, :api_key, key)

        Stream.start_link(owner, tag, fn emit -> answer(messages, settings, emit) end,
          timeout_ms: Keyword.get(settings, :timeout_ms, 5_000)
        )

      {:error, message} ->
        {:error, message}
    end
  end

  # The request, as a vendor's would be: it is handed the context the pipeline
  # built and answers with the stage's own end.
  defp answer(messages, settings, emit) do
    if Orchestrator.request?(messages) do
      orchestrate(messages, settings, emit)
    else
      turn(messages, settings, emit)
    end
  end

  defp orchestrate(messages, settings, emit) do
    if is_pid(settings[:notify]),
      do: send(settings[:notify], {:fake_llm, {:orchestrator, messages, self()}})

    decide(Keyword.get(settings, :orchestrator), messages, emit)
  end

  defp decide(nil, _messages, emit), do: say("Not a decision.", emit)

  defp decide({:fixture, name}, _messages, emit),
    do: @decisions |> Path.join(name) |> File.read!() |> say(emit)

  defp decide(text, _messages, emit) when is_binary(text), do: say(text, emit)

  defp decide(fun, messages, emit) when is_function(fun, 1),
    do: messages |> Orchestrator.snapshot_of() |> fun.() |> say(emit)

  defp decide({:delay, ms, answer}, messages, emit) do
    Process.sleep(ms)
    decide(answer, messages, emit)
  end

  defp decide(:never, _messages, _emit), do: block_forever()
  defp decide({:error, reason}, _messages, _emit), do: {:error, reason}

  defp say(text, emit) do
    emit.({:delta, text})
    {:ok, :stop}
  end

  defp turn(messages, settings, emit) do
    notify(settings, messages)

    cond do
      Keyword.has_key?(settings, :raise) -> raise Keyword.get(settings, :raise)
      Keyword.has_key?(settings, :error) -> {:error, Keyword.get(settings, :error)}
      true -> reply(messages, settings, emit)
    end
  end

  # What the model was asked, for a test that has to see the request: the
  # messages it carried, and — only when there were any — the tools it was
  # offered (TOOL-1).
  defp notify(settings, messages) do
    case Keyword.get(settings, :notify) do
      pid when is_pid(pid) ->
        send(pid, {:fake_llm, {:request, messages, self()}})

        case Keyword.get(settings, :tools) do
          tools when is_list(tools) and tools != [] -> send(pid, {:fake_llm, {:tools, tools}})
          _none -> :ok
        end

      _none ->
        :ok
    end
  end

  defp reply(messages, settings, emit) do
    if answered?(messages) do
      # The request that comes back with a tool's result: the model writes the
      # reply it gives once it has the result, and asks for nothing more.
      reasoning(Keyword.get(settings, :then_reasoning, []), emit)

      deltas(Keyword.get(settings, :then_deltas, Keyword.get(settings, :deltas, [])), emit)
    else
      reasoning(Keyword.get(settings, :reasoning, []), emit)

      deltas(Keyword.get(settings, :deltas, []), emit)

      case Keyword.get(settings, :tool_call) do
        nil -> :ok
        call -> emit.({:tool_call, call})
      end
    end

    if Keyword.get(settings, :never) do
      block_forever()
    else
      {:ok, Keyword.get(settings, :stop_reason, :stop)}
    end
  end

  defp deltas(deltas, emit), do: Enum.each(deltas, &emit.({:delta, &1}))

  defp reasoning(pieces, emit), do: Enum.each(pieces, &emit.({:reasoning, &1}))

  # A request that carries a tool result is one the model has already asked in,
  # so it answers rather than asking the same thing again: a turn that ran a
  # tool is a turn that ends.
  defp answered?(messages) do
    Enum.any?(messages, &(Map.get(&1, :role) == "tool" or Map.get(&1, "role") == "tool"))
  end

  # A request that is never answered: what stopping a stage has to abandon.
  defp block_forever do
    receive do
      :never_comes -> :ok
    end
  end
end
