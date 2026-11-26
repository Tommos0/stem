defmodule VoiceAssistant.FakeLLM do
  @moduledoc false
  # A model provider the tests drive (PROV-2, PROV-4, PROV-9). What to answer is
  # the settings, so one module covers a reply that streams in pieces, one that
  # asks for a tool, one that fails, one that raises and one that never answers
  # — the failure modes a vendor has, without a network (HARNESS-5).
  #
  # - `:deltas` — the pieces of the reply, in order (default `["a reply"]`)
  # - `:tool_call` — a call emitted after the deltas, in the provider's own shape
  # - `:stop_reason` — what the stream ends with (default `:stop`)
  # - `:error` — the stream ends with this error instead of a stop reason
  # - `:raise` — the request raises this instead of answering (PROV-9)
  # - `:never` — the request is never answered, so the stage has to be stopped
  # - `:notify` — a pid to send `{:fake_llm, {:request, messages, task}}` to

  @behaviour VoiceAssistant.Chat.LLM

  alias VoiceAssistant.Chat.LLM.Stream
  alias VoiceAssistant.Providers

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
    case Keyword.get(settings, :notify) do
      nil -> :ok
      pid -> send(pid, {:fake_llm, {:request, messages, self()}})
    end

    cond do
      Keyword.has_key?(settings, :raise) -> raise Keyword.get(settings, :raise)
      Keyword.has_key?(settings, :error) -> {:error, Keyword.get(settings, :error)}
      true -> reply(settings, emit)
    end
  end

  defp reply(settings, emit) do
    Enum.each(Keyword.get(settings, :deltas, []), &emit.({:delta, &1}))

    case Keyword.get(settings, :tool_call) do
      nil -> :ok
      call -> emit.({:tool_call, call})
    end

    if Keyword.get(settings, :never) do
      block_forever()
    else
      {:ok, Keyword.get(settings, :stop_reason, :stop)}
    end
  end

  # A request that is never answered: what stopping a stage has to abandon.
  defp block_forever do
    receive do
      :never_comes -> :ok
    end
  end
end
