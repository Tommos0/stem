defmodule VoiceAssistant.Chat.LLM do
  @moduledoc """
  The model as a stage (PROV-1, PROV-2, PROV-4).

  The model is not fed the way audio is: it is given the whole context when it
  is opened — the turn's messages, already in the OpenAI shape every vendor
  shares — and from then on it only emits. What it emits is the reply as it is
  written, `{:delta, text}`; each tool it asks for, `{:tool_call, call}` with
  the vendor's own JSON string as the call's arguments, so the pipeline parses
  it and this module never guesses a schema; and the end, either
  `{:done, stop_reason}` with the vendor's own reason as an atom (`:stop`,
  `:tool_calls`, …) or `{:error, reason}` for a failure, which is an event and
  never a crash (PROV-9). A model that thinks out loud streams that thinking as
  `{:reasoning, text}` beside the deltas it says, and one that thinks silently
  emits none of it (PROV-16).

  A provider supplies two things: `open/4`, which resolves its key (PROV-7) and
  starts the stream, and the request that produces those events. Everything the
  pipeline reads — the events, the end, the cancellation — is
  `VoiceAssistant.Chat.LLM.Stream`, so a provider is only its vendor's request
  and its vendor's payload.

  A tool schema, when the caller wants one offered, arrives in `settings` under
  `:tools`, in the OpenAI shape, and the provider puts it in its request
  unchanged. Nothing here knows what a tool is.
  """

  alias VoiceAssistant.Chat.LLM.Stream

  @typedoc """
  A tool the model asked for: `arguments` is the vendor's own JSON string.
  """
  @type tool_call :: %{id: String.t() | nil, name: String.t() | nil, arguments: String.t()}

  @type event ::
          {:delta, String.t()}
          | {:reasoning, String.t()}
          | {:tool_call, tool_call()}
          | {:done, atom()}
          | {:error, term()}

  @doc "The provider's defaults, under which the stage's settings are merged (PROV-6)."
  @callback defaults() :: keyword()

  @doc """
  The budget this provider's stage is held to (LAT-9), when it declares one.

  The number is the provider's own and not the machine's, because what a stage
  costs depends on what it answers with: a local voice answers a clause whole,
  counted when its last frame arrives, where a vendor's first frame is all the
  path waits for. A provider that declares nothing here has no budget — its
  stage cannot be over a share nobody named.
  """
  @callback budget() :: keyword()

  @optional_callbacks budget: 0

  @doc """
  Opens a stream for one turn's context, sending `{tag, event}` to `owner`.

  `messages` are OpenAI-shaped maps, passed to the vendor unchanged: the
  pipeline builds them — the final transcript and the turn's tool results, never
  a partial hypothesis (PIPE-9) — and the provider serialises them.

  A stage that cannot be opened at all — a missing key, say — answers
  `{:error, message}` naming the stage rather than raising (PROV-7).
  """
  @callback open(owner :: pid(), tag :: term(), messages :: [map()], settings :: keyword()) ::
              {:ok, Stream.t()} | {:error, String.t()}

  @doc """
  Opens `provider`'s stream for one turn's context, sending `{tag, event}` to
  `owner` (PROV-2, PROV-4).
  """
  @spec open(module(), pid(), term(), [map()], keyword()) ::
          {:ok, Stream.t()} | {:error, String.t()}
  def open(provider, owner, tag, messages, settings) do
    provider.open(owner, tag, messages, settings)
  end

  @doc """
  Ends a stream: the request in flight is abandoned and nothing more is emitted
  (PROV-2, PIPE-6).
  """
  @spec close(Stream.t()) :: :ok
  def close(stream), do: Stream.close(stream)

  @doc """
  Abandons a stream without waiting for it — what a cancelled turn does, so that
  nothing is left to be read later (PIPE-6).
  """
  @spec stop(Stream.t()) :: :ok
  def stop(stream), do: Stream.stop(stream)
end
