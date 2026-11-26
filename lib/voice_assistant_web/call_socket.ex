defmodule VoiceAssistantWeb.CallSocket do
  @moduledoc """
  The audio socket (XPORT-1 to XPORT-4).

  Binary frames are audio in and audio out; text frames are the JSON control
  channel. A call starts with a `start` message and ends when the socket closes
  or the client sends `stop`, so the socket owns nothing that outlives it.
  """

  @behaviour Phoenix.Socket.Transport

  alias VoiceAssistant.Call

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
      _ -> {:push, text(%{type: "error", error: "bad_message"}), state}
    end
  end

  def handle_in({_frame, [opcode: :binary]}, %{call: nil} = state) do
    {:push, text(%{type: "error", error: "no_call"}), state}
  end

  def handle_in({frame, [opcode: :binary]}, state) do
    Call.audio(state.call, frame)
    {:ok, state}
  end

  @impl Phoenix.Socket.Transport
  def handle_info({:voice, {:audio, frame}}, state), do: {:push, {:binary, frame}, state}
  def handle_info({:voice, event}, state), do: {:push, text(encode(event)), state}

  @impl Phoenix.Socket.Transport
  def terminate(_reason, state) do
    if state.call, do: Call.close(state.call)
    :ok
  end

  defp start_call(state, message) do
    id = message["call_id"] || new_id()

    case Call.start(id, self()) do
      {:ok, _pid} ->
        {:push, text(%{type: "started", call_id: id}), %{state | call: id}}

      {:error, {:already_started, _pid}} ->
        {:push, text(%{type: "started", call_id: id}), %{state | call: id}}

      {:error, reason} ->
        {:push, text(%{type: "error", error: inspect(reason)}), state}
    end
  end

  defp stop_call(%{call: nil} = state), do: {:ok, state}

  defp stop_call(state) do
    Call.close(state.call)
    {:push, text(%{type: "stopped"}), %{state | call: nil}}
  end

  defp new_id, do: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)

  defp text(event), do: {:text, Jason.encode!(event)}

  defp encode({:state, state}), do: %{type: "state", state: state}

  defp encode({:partial, %{transcript: transcript}}),
    do: %{type: "partial", transcript: transcript}

  defp encode({:final, %{transcript: transcript}}), do: %{type: "final", transcript: transcript}

  # The assistant's reply, a delta at a time (XPORT-4, LOG-7): the page appends
  # it to the conversation, where no log line goes.
  defp encode({:reply, %{text: text}}), do: %{type: "reply", text: text}

  defp encode({:tool, %{name: name, arguments: arguments}}),
    do: %{type: "tool", name: name, arguments: arguments}

  defp encode({:interrupted, %{reason: reason}}), do: %{type: "interrupted", reason: reason}
  defp encode({:timing, first_audio_ms}), do: %{type: "timing", first_audio_ms: first_audio_ms}
  defp encode({:call_end, reason}), do: %{type: "call_end", reason: to_string(reason)}

  defp encode({:log, %{at: at, kind: kind, text: text}}),
    do: %{type: "log", at: at, kind: kind, text: text}

  defp encode({:error, reason}) when is_binary(reason), do: %{type: "error", error: reason}
  defp encode({:error, reason}), do: %{type: "error", error: inspect(reason)}
  defp encode(other), do: %{type: "event", event: inspect(other)}
end
