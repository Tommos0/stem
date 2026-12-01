defmodule VoiceAssistant.Speech.STT.Stream do
  @moduledoc """
  The stream every HTTP speech-to-text provider shares (PROV-2, PROV-3, PROV-6,
  PROV-9).

  It owns one utterance's audio and the pacing of the hypotheses over it: audio
  arrives as it is captured, and while the user is still speaking the audio so
  far is asked about again every `:partial_interval_ms`, so a hypothesis can
  appear before the speech ends. A vendor supplies only `transcribe/2` and
  never sees the audio's accumulation, a timer or a socket.

  Every way a vendor can go wrong is an event and not an exception: a request
  that fails, a payload that is not a transcript, a provider that raises and a
  request that never answers all arrive as `{:error, reason}`, and the call
  carries on (PROV-9, PIPE-7). Closing the stream abandons the request in
  flight, so a cancelled utterance leaves nothing to be read later (PIPE-6).
  """

  use GenServer

  require Logger

  @type t :: pid()

  @doc """
  Starts a stream for `provider`, sending `{tag, event}` to `owner`.

  `settings` are the stage's settings (PROV-6), and carry the key the provider
  authorises its requests with.
  """
  @spec start_link(module(), pid(), term(), keyword()) :: {:ok, t()} | {:error, term()}
  def start_link(provider, owner, tag, settings) do
    GenServer.start_link(__MODULE__, {provider, owner, tag, settings})
  end

  @doc "Feeds a chunk of the utterance's audio."
  @spec push(t(), binary()) :: :ok
  def push(stream, audio) when is_binary(audio), do: GenServer.cast(stream, {:audio, audio})

  @doc "Asks for the final hypothesis of the audio so far, and stops after it."
  @spec close(t()) :: :ok
  def close(stream), do: GenServer.cast(stream, :close)

  @doc "Stops the stream, abandoning the request in flight (PIPE-6)."
  @spec stop(t()) :: :ok
  def stop(stream), do: GenServer.cast(stream, :stop)

  @doc "Whether the stream is still running."
  @spec alive?(t()) :: boolean()
  def alive?(stream), do: is_pid(stream) and Process.alive?(stream)

  ## server

  @impl true
  def init({provider, owner, tag, settings}) do
    state = %{
      provider: provider,
      owner: owner,
      tag: tag,
      settings: settings,
      audio: <<>>,
      request: nil,
      tick: nil,
      closed?: false,
      partial: nil,
      hypothesis: nil
    }

    {:ok, schedule(state)}
  end

  @impl true
  def handle_cast({:audio, chunk}, state) do
    if state.closed? do
      {:noreply, state}
    else
      {:noreply, %{state | audio: state.audio <> chunk}}
    end
  end

  # Closing asks for the final hypothesis, and abandons whatever partial was in
  # flight for it (PIPE-6).
  def handle_cast(:close, %{audio: <<>>} = state) do
    {:stop, :normal, state |> abandon() |> event({:final, ""})}
  end

  def handle_cast(:close, state) do
    {:noreply, state |> Map.put(:closed?, true) |> abandon() |> ask(:final)}
  end

  def handle_cast(:stop, state), do: {:stop, :normal, abandon(state)}

  # The tick is the stream's own pace, and the stream holds one of them: the
  # ref is cleared as it fires and `schedule/1` replaces a pending one instead
  # of arming another. A timer armed wherever a hypothesis moved would drift
  # into a second, faster pace, and the vendor would be asked more and more
  # often as the utterance went on (PROV-3, PROV-6).
  @impl true
  def handle_info(:tick, state) do
    state = %{state | tick: nil}

    cond do
      state.closed? -> {:noreply, state}
      # A request is still being answered: the next hypothesis waits for it
      # rather than piling another request on top.
      state.request != nil -> {:noreply, schedule(state)}
      true -> {:noreply, hypothesise(state)}
    end
  end

  def handle_info({:reply, ref, result}, %{request: %{ref: ref, kind: :partial}} = state) do
    state = clear_request(state)

    state =
      case result do
        {:ok, ""} -> state
        {:ok, text} -> partial(state, text)
        {:error, reason} -> event(state, {:error, {:stt, reason}})
      end

    {:noreply, schedule(state)}
  end

  # The final hypothesis, and the stream's last act.
  def handle_info({:reply, ref, result}, %{request: %{ref: ref, kind: :final}} = state) do
    state =
      case result do
        {:ok, text} -> event(state, {:final, text})
        {:error, reason} -> event(state, {:error, {:stt, reason}})
      end

    {:stop, :normal, clear_request(state)}
  end

  def handle_info({:timeout, ref}, %{request: %{ref: ref, kind: kind}} = state) do
    Logger.warning("speech to text: the #{kind} request did not answer")

    state = state |> clear_request() |> event({:error, {:stt, :timeout}})

    case kind do
      :partial -> {:noreply, schedule(state)}
      :final -> {:stop, :normal, state}
    end
  end

  # A reply to a request the stream abandoned, or a tick from a timer it
  # replaced: nothing to do, and nothing to read later.
  def handle_info(_late, state), do: {:noreply, state}

  ## hypotheses

  # A tick with enough audio to ask about: the audio so far is transcribed
  # again, which is what makes the hypothesis roll forward as the user speaks.
  defp hypothesise(state) do
    if audio_ms(state) < Keyword.get(state.settings, :min_audio_ms, 200) do
      schedule(state)
    else
      ask(state, :partial)
    end
  end

  # PROV-11: a partial carries only what successive hypotheses agree on, and
  # only more of it as they agree on more, so a transcript read as it arrives
  # only ever grows — a vendor that revises a word ("Watch" for "What") cannot
  # take back what was already read. The pace is the caller's, so neither
  # branch arms a timer here (PROV-6).
  defp partial(state, text) do
    agreed = agreed_words(state.hypothesis, text)
    state = %{state | hypothesis: text}

    if byte_size(agreed) > byte_size(state.partial || ""),
      do: state |> event({:partial, agreed}) |> Map.put(:partial, agreed),
      else: state
  end

  # The words two hypotheses have both finished. The first hypothesis agrees
  # with nothing, and the last word of what they share is left out, because a
  # word still being written is not a word to show yet.
  defp agreed_words(nil, _text), do: ""

  defp agreed_words(previous, text) do
    case :binary.split(common_prefix(previous, text), " ", [:global]) |> Enum.drop(-1) do
      [] -> ""
      words -> Enum.join(words, " ")
    end
  end

  # The start two hypotheses share, codepoint by codepoint.
  defp common_prefix(<<char::utf8, rest::binary>>, <<char::utf8, tail::binary>>),
    do: <<char::utf8, common_prefix(rest, tail)::binary>>

  defp common_prefix(_one, _other), do: ""

  defp event(state, event) do
    send(state.owner, {state.tag, event})
    state
  end

  ## the vendor's request, in flight

  defp ask(state, kind) do
    ref = make_ref()
    provider = state.provider
    # The provider is told which of the two it is answering, so a service that
    # cannot do both at once can put the final first (SHERPA-17).
    settings = Keyword.put(state.settings, :kind, kind)
    audio = state.audio
    owner = self()

    {:ok, pid} =
      Task.start(fn -> send(owner, {:reply, ref, transcribe(provider, audio, settings)}) end)

    timeout = Keyword.get(settings, :timeout_ms, 10_000)

    # What the vendor is asked, and with how much audio: the line a stray
    # transcript is traced back through (LOG-1).
    state = event(state, {:request, %{kind: kind, audio_ms: audio_ms(state)}})

    request = %{
      ref: ref,
      pid: pid,
      kind: kind,
      timer: Process.send_after(self(), {:timeout, ref}, timeout)
    }

    %{state | request: request}
  end

  # A provider that raises is a stage that failed, not a call that crashed
  # (PROV-9).
  defp transcribe(provider, audio, settings) do
    provider.transcribe(audio, settings)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp abandon(%{request: nil} = state), do: state

  defp abandon(%{request: request} = state) do
    Process.cancel_timer(request.timer)
    if Process.alive?(request.pid), do: Process.exit(request.pid, :kill)
    %{state | request: nil}
  end

  defp clear_request(%{request: nil} = state), do: state

  defp clear_request(%{request: request} = state) do
    Process.cancel_timer(request.timer)
    %{state | request: nil}
  end

  ## timing

  defp schedule(%{closed?: true} = state), do: state

  defp schedule(state) do
    state = cancel_tick(state)

    ref =
      Process.send_after(self(), :tick, Keyword.get(state.settings, :partial_interval_ms, 500))

    %{state | tick: ref}
  end

  defp cancel_tick(%{tick: nil} = state), do: state

  defp cancel_tick(%{tick: ref} = state) do
    Process.cancel_timer(ref)
    %{state | tick: nil}
  end

  defp audio_ms(state) do
    rate = Keyword.get(state.settings, :sample_rate, 16_000)
    div(byte_size(state.audio) * 1000, 2 * rate)
  end
end
