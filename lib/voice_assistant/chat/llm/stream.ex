defmodule VoiceAssistant.Chat.LLM.Stream do
  @moduledoc """
  The stream every model provider shares (PROV-2, PROV-4, PROV-9).

  It owns one request: the provider's own function runs in a process that
  reports what it reads to this one, and this one forwards it to the owner as
  `{tag, event}`. A vendor therefore never sees the owner, the tag or the
  cancellation, and every way it can go wrong is an event rather than an
  exception: a request that fails, a payload that is not what the vendor
  documents, a provider that raises and a request that never answers all arrive
  as `{tag, {:error, reason}}`, and the call carries on (PROV-9, PIPE-7).

  The provider's request is a function of one argument — the way it emits:

      fn emit ->
        emit.({:delta, "Hello"})
        emit.({:tool_call, %{id: "call_1", name: "get_time", arguments: "{}"}})
        {:ok, :tool_calls}
      end

  It returns `{:ok, stop_reason}`, which ends the stream with
  `{tag, {:done, stop_reason}}`, or `{:error, reason}`, which ends it with
  `{tag, {:error, {:llm, reason}}}`. The stage always ends with one of the two,
  so a pipeline reading it is never left waiting (PROV-4, PROV-9).
  """

  use GenServer

  require Logger

  @type t :: pid()

  @typedoc "What a provider emits while it reads: the parts that are not the end."
  @type event :: {:delta, String.t()} | {:tool_call, VoiceAssistant.Chat.LLM.tool_call()}

  @typedoc "How a provider's request emits."
  @type emit :: (event() -> any())

  @typedoc "What a provider's request answers with once it has emitted everything."
  @type result :: {:ok, atom()} | {:error, term()}

  @timeout_ms 30_000

  @doc """
  Starts a stream for one request, sending `{tag, event}` to `owner`.

  `request` is `fun(emit)` and returns `{:ok, stop_reason}` or
  `{:error, reason}`; `:timeout_ms` is how long the whole request may take
  before the stage is failed with `:timeout`.
  """
  @spec start_link(pid(), term(), (emit() -> result()), keyword()) :: GenServer.on_start()
  def start_link(owner, tag, request, options \\ []) when is_function(request, 1) do
    GenServer.start_link(__MODULE__, {owner, tag, request, options})
  end

  @doc """
  Ends a stream, and returns once it is gone: what the pipeline does when the
  reply is over or a cancelled turn is closed, so that nothing more is read out
  of a vendor that is still talking (PROV-2, PIPE-6).
  """
  @spec close(t()) :: :ok
  def close(stream) do
    GenServer.stop(stream, :normal)
  catch
    # A stream that has already ended — the usual case, since the end is the
    # stream's own last act — has nothing left to close.
    :exit, _reason -> :ok
  end

  @doc """
  Abandons a stream without waiting for it: the request in flight is killed and
  the process stops, but the caller does not wait for either (PIPE-6).
  """
  @spec stop(t()) :: :ok
  def stop(stream), do: GenServer.cast(stream, :stop)

  ## server

  @impl true
  def init({owner, tag, request, options}) do
    stream = self()
    emit = fn event -> send(stream, {:emit, event}) end
    timeout_ms = Keyword.get(options, :timeout_ms, @timeout_ms)

    {:ok,
     %{
       owner: owner,
       tag: tag,
       request: start_request(request, emit, timeout_ms),
       timeout_ms: timeout_ms
     }}
  end

  @impl true
  def handle_cast(:stop, state), do: {:stop, :normal, state}

  @impl true
  def handle_info({:emit, event}, state) do
    send(state.owner, {state.tag, event})
    {:noreply, state}
  end

  # The request is over, and its answer is the stage's last word: the reason the
  # stream ended, or why it failed (PROV-4, PROV-9).
  def handle_info({:reply, ref, result}, %{request: %{ref: ref}} = state) do
    {:stop, :normal, state |> finish(result) |> abandon()}
  end

  # A vendor that never answers is a stage that failed, not an utterance that
  # waits for it (PROV-9, PIPE-7).
  def handle_info({:timeout, ref}, %{request: %{ref: ref}} = state) do
    Logger.warning("the model did not answer within #{state.timeout_ms} ms")

    send(state.owner, {state.tag, {:error, {:llm, :timeout}}})
    {:stop, :normal, abandon(state)}
  end

  # A reply to a request the stream abandoned: nothing to do, and nothing to be
  # read later.
  def handle_info(_late, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: abandon(state)

  ## the provider's request, in flight

  # The request runs in its own process and is linked to this one: the stage
  # going away takes the request with it, whatever ends the stage (PIPE-6).
  defp start_request(request, emit, timeout_ms) do
    stream = self()
    ref = make_ref()

    {:ok, pid} = Task.start_link(fn -> send(stream, {:reply, ref, run(request, emit)}) end)

    %{ref: ref, pid: pid, timer: Process.send_after(self(), {:timeout, ref}, timeout_ms)}
  end

  # A provider that raises is a stage that failed, not a call that crashed
  # (PROV-9).
  defp run(request, emit) do
    request.(emit)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp finish(state, {:ok, stop_reason}) do
    send(state.owner, {state.tag, {:done, stop_reason}})
    state
  end

  defp finish(state, {:error, reason}) do
    send(state.owner, {state.tag, {:error, {:llm, reason}}})
    state
  end

  defp abandon(%{request: nil} = state), do: state

  defp abandon(%{request: request} = state) do
    Process.cancel_timer(request.timer)
    # Unlinked before it is killed, so that the request's own death — which is
    # this process's doing — is not an exit signal back at it.
    Process.unlink(request.pid)
    Process.exit(request.pid, :kill)
    %{state | request: nil}
  end
end
