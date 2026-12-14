defmodule VoiceAssistant.Tools do
  @moduledoc """
  The tools a call offers the model, and the grant that decides which (TOOL-1,
  TOOL-2, TOOL-3).

  A tool declares the capability it needs, and the model is offered only the
  tools whose capability the user has granted (TOOL-1). The grant is
  configuration — `config :voice_assistant, :tools, granted: ["clock:read"]` —
  and it is read once, when the call starts, so what a call offers is fixed for
  the whole call and a grant changed during one takes effect at the next
  (TOOL-2). Nothing is approved per call: on the audio path the grant is the
  authorisation (TOOL-4), which is why a capability should be as narrow as the
  task it covers.

  A tool the model asks for that is not in the offer is answered as unavailable
  and is never run (TOOL-3): the offer is the only place the loop looks a name
  up in, so a name the model invented is not a tool.

  A tool may declare that it does not answer inside the turn (`async?/0`,
  ASYNC-1): its call starts a background task the call owns, and the model is
  told at once that it has started (ASYNC-2). That declaration is code, like the
  rest of what a tool is; the grant is still what authorises it.
  """

  @default_timeout_ms 5_000
  @default_task_timeout_ms 300_000
  @default_output_limit 4_000

  @default_tools [
    VoiceAssistant.Tools.Clock,
    VoiceAssistant.Tools.Elia.Ask,
    VoiceAssistant.Tools.Elia.Topic,
    VoiceAssistant.Tools.Elia.Unwatch,
    VoiceAssistant.Tools.Hearing,
    VoiceAssistant.Tools.Hearings,
    VoiceAssistant.Tools.Quiet,
    VoiceAssistant.Tools.Voice,
    VoiceAssistant.Tools.Voices
  ]

  @defaults [
    granted: [],
    tools: @default_tools,
    tool_timeout_ms: @default_timeout_ms,
    task_timeout_ms: @default_task_timeout_ms,
    tool_output_limit: @default_output_limit
  ]

  @typedoc "A tool as the offer carries it: what the model is shown and what runs."
  @type tool :: %{
          name: String.t(),
          capability: String.t(),
          schema: map(),
          module: module(),
          async?: boolean()
        }

  @doc "The capability a tool needs, which is what the grant is made of (TOOL-1)."
  @callback capability() :: String.t()

  @doc "The tool as the model is offered it, in the vendor's own shape (TOOL-1)."
  @callback schema() :: map()

  @doc """
  Runs the tool on the arguments the model sent, answering what it found.

  Nothing here waits on the tool: a tool that runs too long is cut off by the
  turn that started it (TOOL-5).
  """
  @callback run(arguments :: map(), settings :: keyword()) ::
              {:ok, String.t()} | {:error, term()}

  @doc """
  Whether the tool's call runs in the background rather than inside the turn
  (ASYNC-1). A tool that does not define it is synchronous.
  """
  @callback async?() :: boolean()

  @optional_callbacks async?: 0

  @doc """
  The tools' settings: the defaults here, under what is configured, under a
  call's own — `Providers.settings/1` does the same for a stage.

  A call's own settings are how a test offers a tool of its own without
  changing what the build offers (HARNESS-5).
  """
  @spec settings(keyword()) :: keyword()
  def settings(opts \\ []) do
    @defaults |> Keyword.merge(configured()) |> Keyword.merge(opts)
  end

  @doc """
  The tools this build knows: the modules the tools' settings name.

  A tool is code — what it is offered as, and what it does — and the grant is
  configuration, so the registry is the build's and the grant is the user's.
  """
  @spec all(keyword()) :: [tool()]
  def all(settings \\ settings()),
    do: settings |> Keyword.get(:tools, @default_tools) |> Enum.map(&tool/1)

  @doc "The tools a grant covers: those whose capability the user granted (TOOL-1)."
  @spec granted(keyword()) :: [tool()]
  def granted(settings) do
    caps = Keyword.get(settings, :granted, [])
    Enum.filter(all(settings), &(&1.capability in caps))
  end

  @doc """
  The tools a request offers: the schemas of the tools the grant covers, and no
  others (TOOL-1).
  """
  @spec offered(keyword()) :: [map()]
  def offered(settings \\ settings()), do: settings |> granted() |> schemas()

  @doc """
  The schemas of tools already in hand, for a later round of the same call
  (TOOL-2): what the call offered is what it goes on offering.
  """
  @spec schemas([tool()]) :: [map()]
  def schemas(tools), do: Enum.map(tools, & &1.schema)

  @doc """
  The tool a call offered under this name, or `:error` (TOOL-3).

  The name the model asked for is looked up in the offer the call made and
  nowhere else, so a tool the user did not grant is not reachable by name.
  """
  @spec find([tool()], String.t()) :: {:ok, tool()} | :error
  def find(tools, name) do
    case Enum.find(tools, &(&1.name == name)) do
      nil -> :error
      tool -> {:ok, tool}
    end
  end

  @doc """
  Runs a tool on the arguments the model sent, with the tools' settings.

  The arguments arrive as the vendor's own JSON string, which is parsed here so
  that a tool is written against a map. A tool that raises, or that answers
  something that is not a result, is a tool that failed rather than a call that
  crashed: what the model is told about it is the turn's business.
  """
  @spec run(tool(), String.t() | nil, keyword()) :: {:ok, String.t()} | {:error, term()}
  def run(tool, arguments, settings) do
    case parse(arguments) do
      {:ok, parsed} -> safely(fn -> tool.module.run(parsed, settings) end)
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "The deadline of a tool call (TOOL-5)."
  @spec timeout_ms(keyword()) :: pos_integer()
  def timeout_ms(settings), do: positive(settings, :tool_timeout_ms, @default_timeout_ms)

  @doc """
  The deadline of a background task (ASYNC-14): what bounds an asynchronous
  tool instead of the turn's `timeout_ms/1` (TOOL-9).
  """
  @spec task_timeout_ms(keyword()) :: pos_integer()
  def task_timeout_ms(settings),
    do: positive(settings, :task_timeout_ms, @default_task_timeout_ms)

  @doc "How much of a tool's result the model is given (TOOL-8)."
  @spec output_limit(keyword()) :: pos_integer()
  def output_limit(settings), do: positive(settings, :tool_output_limit, @default_output_limit)

  defp configured do
    case Application.get_env(:voice_assistant, :tools, []) do
      settings when is_list(settings) -> settings
      _none -> []
    end
  end

  # A tool's name is the one its schema offers the model: the schema is what the
  # model sees, so a second name here could only disagree with it.
  defp tool(module) do
    schema = module.schema()

    %{
      name: schema["function"]["name"],
      capability: module.capability(),
      schema: schema,
      module: module,
      async?: async?(module)
    }
  end

  # ASYNC-1: a tool that declares nothing answers inside the turn.
  defp async?(module) do
    Code.ensure_loaded(module)
    function_exported?(module, :async?, 0) and module.async?() == true
  end

  defp parse(nil), do: {:ok, %{}}
  defp parse(""), do: {:ok, %{}}

  defp parse(arguments) when is_binary(arguments) do
    case Jason.decode(arguments) do
      {:ok, object} when is_map(object) -> {:ok, object}
      {:ok, other} -> {:error, {:arguments, other}}
      {:error, error} -> {:error, {:arguments, error}}
    end
  end

  defp parse(arguments), do: {:error, {:arguments, arguments}}

  defp safely(fun) do
    case fun.() do
      {:ok, text} when is_binary(text) -> {:ok, text}
      {:error, reason} -> {:error, reason}
      other -> {:error, {:not_a_result, other}}
    end
  rescue
    error -> {:error, error}
  end

  defp positive(settings, key, default) do
    case Keyword.get(settings, key) do
      value when is_integer(value) and value > 0 -> value
      _none -> default
    end
  end
end
