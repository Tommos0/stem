defmodule VoiceAssistant.Chat.LLM.OpenRouter do
  @moduledoc """
  OpenRouter's chat completions, streamed (PROV-4, PROV-7, PROV-8, PROV-9,
  PROV-10).

  The request is one `POST` to `/chat/completions` with `"stream": true`, and
  the answer is server-sent events: one chat completion chunk per `data:` line,
  ended by `data: [DONE]`. Each chunk's `choices[0].delta.content` is a piece of
  the reply and is emitted as it arrives; a delta's `reasoning` is what the model
  thought before it answered, and is emitted as `{:reasoning, text}` rather than
  spoken (PROV-16); a delta's `tool_calls` are accumulated into a whole call and
  emitted when the call is complete; and the chunk's
  `finish_reason` is the stop reason the stream ends with (PROV-4).

  The key is the stage's own (`:llm`), and a stage without one fails with a
  message naming it rather than raising (PROV-7). The request is built and its
  answer parsed here, so both are tested against an in-process `Plug` with no
  network and no key (PROV-8), and a status, a body or a chunk that is not what
  this documents comes back as an error the pipeline handles (PROV-9).
  """

  @behaviour VoiceAssistant.Chat.LLM

  alias VoiceAssistant.Chat.LLM.Stream
  alias VoiceAssistant.Providers

  @default_url "https://openrouter.ai/api/v1"
  # A small, widely available model, so a stage with no model configured still
  # answers; `OPENROUTER_MODEL` names another without a code change (PROV-6).
  @default_model "openai/gpt-4o-mini"
  @default_timeout_ms 30_000

  @stop_reasons %{
    "stop" => :stop,
    "tool_calls" => :tool_calls,
    "length" => :length,
    "content_filter" => :content_filter,
    "error" => :error
  }

  @impl true
  def defaults do
    [
      provider: __MODULE__,
      model: System.get_env("OPENROUTER_MODEL") || @default_model,
      url: @default_url,
      api_key: nil,
      timeout_ms: @default_timeout_ms,
      plug: nil
    ]
  end

  @impl true
  def open(owner, tag, messages, settings) do
    case Providers.key(:llm, settings) do
      {:ok, key} ->
        settings = Keyword.put(settings, :api_key, key)

        Stream.start_link(owner, tag, fn emit -> request(messages, settings, emit) end,
          timeout_ms: Keyword.get(settings, :timeout_ms, @default_timeout_ms)
        )

      {:error, message} ->
        {:error, message}
    end
  end

  @doc """
  One streamed chat completion: its deltas and tool calls are handed to `emit`
  as they are read, and the answer is the reason the stream ended (PROV-4).
  """
  @spec request([map()], keyword(), Stream.emit()) :: Stream.result()
  def request(messages, settings, emit) do
    case Req.post(request_options(messages, settings)) do
      {:ok, %{status: 200, body: body}} -> read(body, emit)
      {:ok, %{status: status}} -> {:error, {:status, status}}
      {:error, reason} -> {:error, {:request, reason}}
    end
  end

  @doc """
  The request itself: the endpoint, the bearer key, the body and where the
  answer is read — with the proxy the environment names (PROV-10), which the
  HTTP client does not read for itself.
  """
  @spec request_options([map()], keyword()) :: keyword()
  def request_options(messages, settings) do
    [
      url: endpoint(Keyword.fetch!(settings, :url)),
      auth: {:bearer, Keyword.fetch!(settings, :api_key)},
      json: body(messages, settings),
      into: :self,
      retry: false,
      receive_timeout: Keyword.get(settings, :timeout_ms, @default_timeout_ms)
    ]
    |> put_plug(settings)
    |> Keyword.merge(Application.get_env(:voice_assistant, :req_options, []))
  end

  ## the request

  defp body(messages, settings) do
    %{"model" => Keyword.fetch!(settings, :model), "messages" => messages, "stream" => true}
    |> put_tools(settings)
  end

  # The tools the caller offers, in the vendor's own shape, passed through: what
  # a tool is belongs to the pipeline, and a stage with none sends no `tools`.
  defp put_tools(body, settings) do
    case Keyword.get(settings, :tools) do
      tools when is_list(tools) and tools != [] -> Map.put(body, "tools", tools)
      _none -> body
    end
  end

  # The configuration names the API's base; the endpoint is appended to it, and
  # a value that already names it is left alone.
  defp endpoint(url) do
    url = String.trim_trailing(url, "/")

    if String.ends_with?(url, "/chat/completions"), do: url, else: url <> "/chat/completions"
  end

  defp put_plug(options, settings) do
    case Keyword.get(settings, :plug) do
      nil -> options
      plug -> Keyword.put(options, :plug, plug)
    end
  end

  ## the answer

  # The body is read as it arrives, so the reply is spoken while it is still
  # being written (PROV-2, PROV-4).
  defp read(body, emit) do
    state = %{buffer: "", tool_call: nil, stop_reason: nil}

    result =
      Enum.reduce_while(body, {:ok, state}, fn chunk, {:ok, state} ->
        case feed(state, chunk, emit) do
          {:ok, state} -> {:cont, {:ok, state}}
          {:halt, state} -> {:halt, {:ok, state}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, state} -> finish(state, emit)
      {:error, reason} -> {:error, reason}
    end
  end

  # The body's last line need not end with a newline, so what is left of the
  # buffer is read as the last line; a body that is not the stream at all is
  # then an error rather than a reply that never came (PROV-9).
  defp finish(%{buffer: ""} = state, emit) do
    state = flush(state, emit)
    {:ok, state.stop_reason || :stop}
  end

  defp finish(%{buffer: buffer} = state, emit) do
    case line(%{state | buffer: ""}, buffer, emit) do
      {:ok, state} -> finish(state, emit)
      {:halt, state} -> finish(state, emit)
      {:error, reason} -> {:error, reason}
    end
  end

  # A line can be split across two chunks of the body, so the bytes are held
  # back to the last newline and only whole lines are read.
  defp feed(state, chunk, emit) do
    {lines, rest} = lines(state.buffer <> chunk)
    read_lines(lines, %{state | buffer: rest}, emit)
  end

  defp read_lines([], state, _emit), do: {:ok, state}

  defp read_lines([line | rest], state, emit) do
    case line(state, line, emit) do
      {:ok, state} -> read_lines(rest, state, emit)
      {:halt, state} -> {:halt, state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp lines(buffer) do
    parts = String.split(buffer, "\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  # A blank line separates events and a line starting with `:` is a comment —
  # OpenRouter's own keep-alive is one — so neither is an event.
  defp line(state, "", _emit), do: {:ok, state}
  defp line(state, ":" <> _comment, _emit), do: {:ok, state}

  defp line(state, "data:" <> payload, emit) do
    case String.trim(payload) do
      "[DONE]" -> {:halt, flush(state, emit)}
      json -> decode(state, json, emit)
    end
  end

  # Anything else is not what this vendor documents, and is an error rather than
  # a reply (PROV-9).
  defp line(_state, other, _emit), do: {:error, {:unexpected_line, brief(other)}}

  defp decode(state, json, emit) do
    case Jason.decode(json) do
      {:ok, decoded} -> chunk(state, decoded, emit)
      {:error, _reason} -> {:error, {:unexpected, brief(json)}}
    end
  end

  # A vendor error arrives in the stream as a chunk of its own.
  defp chunk(_state, %{"error" => error}, _emit), do: {:error, {:vendor, error}}

  defp chunk(state, %{"choices" => choices}, emit) when is_list(choices) do
    case choices do
      [] -> {:ok, state}
      [choice | _rest] -> choice(state, choice, emit)
    end
  end

  defp chunk(_state, decoded, _emit), do: {:error, {:unexpected, decoded}}

  defp choice(state, choice, emit) when is_map(choice) do
    state = %{state | stop_reason: stop_reason(choice["finish_reason"]) || state.stop_reason}

    case text(choice["delta"]) do
      nil -> :ok
      text -> emit.({:delta, text})
    end

    case reasoning(choice["delta"]) do
      nil -> :ok
      thought -> emit.({:reasoning, thought})
    end

    tool_calls(state, choice["delta"], emit)
  end

  defp choice(_state, choice, _emit), do: {:error, {:unexpected, choice}}

  # A delta with no content carries a role, a tool call or the stop reason: it
  # is not something to speak.
  defp text(%{"content" => content}) when is_binary(content) and content != "", do: content
  defp text(_delta), do: nil

  # A delta's `reasoning` is the model thinking out loud: it is the vendor's own
  # field for it, it is not something to speak, and a stream whose model thinks
  # silently carries none (PROV-16).
  defp reasoning(%{"reasoning" => reasoning}) when is_binary(reasoning) and reasoning != "",
    do: reasoning

  defp reasoning(_delta), do: nil

  defp tool_calls(state, %{"tool_calls" => calls}, emit) when is_list(calls) do
    Enum.reduce_while(calls, {:ok, state}, fn call, {:ok, state} ->
      case tool_call(state, call, emit) do
        {:ok, state} -> {:cont, {:ok, state}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp tool_calls(state, _delta, _emit), do: {:ok, state}

  # A tool call arrives in pieces: its id and name with the first one, and its
  # arguments as a JSON string that grows over the deltas that follow, so only
  # the concatenation is a call the pipeline can hand a tool. The pieces are
  # accumulated here and emitted as soon as the call is complete — when the next
  # call's index moves on, or the stream ends — so a turn whose tool is slow
  # starts it while the rest of the answer is still being written.
  defp tool_call(state, %{"index" => index} = piece, emit) do
    state =
      if state.tool_call && state.tool_call.index != index, do: flush(state, emit), else: state

    pending = state.tool_call || %{index: index, id: nil, name: nil, arguments: ""}
    function = piece["function"] || %{}

    pending = %{
      pending
      | id: pending.id || piece["id"],
        name: pending.name || function["name"],
        arguments: pending.arguments <> (function["arguments"] || "")
    }

    {:ok, %{state | tool_call: pending}}
  end

  defp tool_call(_state, piece, _emit), do: {:error, {:unexpected, piece}}

  defp flush(%{tool_call: nil} = state, _emit), do: state

  defp flush(%{tool_call: pending} = state, emit) do
    emit.({:tool_call, %{id: pending.id, name: pending.name, arguments: pending.arguments}})
    %{state | tool_call: nil}
  end

  defp stop_reason(nil), do: nil
  defp stop_reason(reason) when is_binary(reason), do: Map.get(@stop_reasons, reason, :unknown)
  defp stop_reason(_reason), do: nil

  # What an error carries of a payload that is not the vendor's: enough to
  # recognise it, not a whole body in a log line.
  defp brief(text) when is_binary(text), do: String.slice(text, 0, 120)
  defp brief(other), do: other

  # LAT-9: the model's first token measured 763 to 964 ms against this vendor on
  # this machine, and 750 is the share a call is reported over
  # (`specs/latency.md`).
  @impl true
  def budget, do: [llm_budget_ms: 750]
end
