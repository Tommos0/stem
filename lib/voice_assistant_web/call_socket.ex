defmodule VoiceAssistantWeb.CallSocket do
  @moduledoc """
  The audio socket (XPORT-1 to XPORT-4).

  Binary frames are audio in and audio out; text frames are the JSON control
  channel. A call starts with a `start` message and ends when the socket closes
  or the client sends `stop`, so the socket owns nothing that outlives it.
  """

  @behaviour Phoenix.Socket.Transport

  alias VoiceAssistant.Call
  alias VoiceAssistantWeb.SocketEvents, as: Events

  # A socket mounted with `Phoenix.Endpoint.socket/3` is a transport socket:
  # the transport calls `connect/1` before the connection is upgraded
  # (`child_spec/1` once, when the endpoint boots), and only then hands the
  # connection to `WebSockAdapter`, which drives the rest of the callbacks
  # below (XPORT-1). A module that implements `WebSock` alone raises in
  # `connect/1`, so every connection is a 500.
  @impl Phoenix.Socket.Transport
  def child_spec(_opts), do: :ignore

  @impl Phoenix.Socket.Transport
  def connect(_transport_info), do: {:ok, %{call: nil}}

  @impl Phoenix.Socket.Transport
  def init(_opts), do: {:ok, %{call: nil}}

  @impl Phoenix.Socket.Transport
  def handle_in({payload, [opcode: :text]}, state) do
    case Jason.decode(payload) do
      {:ok, %{"type" => "start"} = message} -> start_call(state, message)
      {:ok, %{"type" => "stop"}} -> stop_call(state)
      _ -> {:push, Events.error("bad_message"), state}
    end
  end

  def handle_in({_frame, [opcode: :binary]}, %{call: nil} = state) do
    {:push, Events.error("no_call"), state}
  end

  def handle_in({frame, [opcode: :binary]}, state) do
    Call.audio(state.call, frame)
    {:ok, state}
  end

  @impl Phoenix.Socket.Transport
  def handle_info({:voice, {:audio, frame}}, state), do: {:push, {:binary, frame}, state}
  def handle_info({:voice, event}, state), do: {:push, Events.text(Events.encode(event)), state}

  @impl Phoenix.Socket.Transport
  def terminate(_reason, state) do
    if state.call, do: Call.close(state.call)
    :ok
  end

  defp start_call(state, message) do
    id = message["call_id"] || new_id()

    # XPORT-4: the `start` names the session this call continues, or none to
    # begin one (SESS-10, SESS-11).
    case Call.start(id, self(), session: message["session_id"]) do
      {:ok, _pid} ->
        {:push, started(id), %{state | call: id}}

      {:error, {:already_started, _pid}} ->
        {:push, started(id), %{state | call: id}}

      {:error, reason} ->
        {:push, Events.error(reason_text(reason)), state}
    end
  end

  # XPORT-4: the page is told the call, and the session it belongs to — the one
  # it continued, or the one this call began (SESS-11).
  defp started(id), do: Events.text(%{type: "started", call_id: id, session_id: Call.session(id)})

  # A refusal is a message the page can show (XPORT-4): a call asked to continue
  # a session that is not there says which id it was (SESS-8).
  defp reason_text({:no_session, id}), do: "no such session: #{inspect(id)}"
  defp reason_text(reason), do: inspect(reason)

  defp stop_call(%{call: nil} = state), do: {:ok, state}

  defp stop_call(state) do
    Call.close(state.call)
    {:push, Events.text(%{type: "stopped"}), %{state | call: nil}}
  end

  defp new_id, do: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
end
