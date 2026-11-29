defmodule VoiceAssistantWeb.LabSocket do
  @moduledoc """
  A lab page's socket (LAB-1, LAB-3, LAB-4, LAB-9).

  The page is the one the socket was dialled at — `endpoint.ex` mounts it at
  `/lab/:page/socket`, so the page is in the path and not in the `start`
  message — and the call is started with exactly that page's stages (LAB-1).
  What the client sends is the vendor and model chosen per stage, which
  `Lab.choice/2` turns into the call's settings or refuses with a message
  (LAB-8, LAB-9).

  It is the call page's socket with two differences. A page whose first stage
  is detection takes audio in and a page whose first stage is the model or the
  voice takes a text message (LAB-3). And only a page that runs synthesis is
  written audio (LAB-4): the other pages' calls send control events alone — a
  capture, which is the audio a page asked for the stage to be given, among them
  (LAB-13, LAB-15).
  """

  @behaviour Phoenix.Socket.Transport

  alias VoiceAssistant.Call
  alias VoiceAssistant.Lab
  alias VoiceAssistantWeb.SocketEvents, as: Events

  @impl Phoenix.Socket.Transport
  def child_spec(_opts), do: :ignore

  @impl Phoenix.Socket.Transport
  def connect(%{params: params}) when is_map(params) do
    case Lab.page(Map.get(params, "page") || "") do
      nil -> {:error, :unknown_page}
      page -> {:ok, %{page: page, call: nil}}
    end
  end

  def connect(_transport_info), do: {:error, :unknown_page}

  # The page `connect/1` read is the socket's state for the whole connection.
  @impl Phoenix.Socket.Transport
  def init(state), do: {:ok, state}

  @impl Phoenix.Socket.Transport
  def handle_in({payload, [opcode: :text]}, state) do
    case Jason.decode(payload) do
      {:ok, %{"type" => "start"} = message} -> start_call(state, message)
      {:ok, %{"type" => "text"} = message} -> send_text(state, message)
      {:ok, %{"type" => "stop"}} -> stop_call(state)
      _ -> {:push, Events.error("bad_message"), state}
    end
  end

  def handle_in({frame, [opcode: :binary]}, %{page: page} = state) do
    if audio_page?(page) do
      case state.call do
        nil ->
          {:push, Events.error("no_call"), state}

        id ->
          Call.audio(id, frame)
          {:ok, state}
      end
    else
      {:push, Events.error("#{page.name} takes text, not audio"), state}
    end
  end

  @impl Phoenix.Socket.Transport
  def handle_info({:voice, {:audio, frame}}, %{page: page} = state) do
    # Audio out is the synthesis stage's product, so a page that runs no
    # synthesis is written control events alone (LAB-4).
    if runs?(page, :tts), do: {:push, {:binary, frame}, state}, else: {:ok, state}
  end

  def handle_info({:voice, event}, state), do: {:push, Events.text(Events.encode(event)), state}

  @impl Phoenix.Socket.Transport
  def terminate(_reason, state) do
    if state.call, do: Call.close(state.call)
    :ok
  end

  defp start_call(state, message) do
    id = message["call_id"] || new_id()

    case Lab.choice(state.page, message["choices"] || %{}) do
      {:ok, settings} ->
        start(state, id, settings)

      {:error, reason} ->
        # A choice configuration does not offer starts no call: the page is told
        # what is wrong with it and nothing is opened (LAB-8).
        {:push, Events.error(reason), state}
    end
  end

  defp start(state, id, settings) do
    # A lab page's call belongs to no session and is not recorded (REC-1).
    case Call.start(id, self(), Keyword.put(settings, :session, :none)) do
      {:ok, _pid} ->
        {:push, Events.text(%{type: "started", call_id: id}), %{state | call: id}}

      {:error, {:already_started, _pid}} ->
        {:push, Events.text(%{type: "started", call_id: id}), %{state | call: id}}

      {:error, reason} ->
        {:push, Events.error(inspect(reason)), state}
    end
  end

  # A text page's turn (LAB-3): the model answers what was typed, and there is
  # no audio in it, so a call has to be started first.
  defp send_text(%{page: page} = state, message) do
    cond do
      audio_page?(page) ->
        {:push, Events.error("#{page.name} takes audio, not text"), state}

      state.call == nil ->
        {:push, Events.error("no_call"), state}

      not is_binary(message["text"]) ->
        {:push, Events.error("bad_message"), state}

      true ->
        Call.text(state.call, message["text"])
        {:ok, state}
    end
  end

  defp stop_call(%{call: nil} = state), do: {:ok, state}

  defp stop_call(state) do
    Call.close(state.call)
    {:push, Events.text(%{type: "stopped"}), %{state | call: nil}}
  end

  # The page's input is the page's own (LAB-3): a microphone for a page whose
  # first stage is detection, text for a page that starts at the model or the
  # voice. It is read here rather than derived again.
  defp audio_page?(page), do: page.input == :microphone

  defp runs?(page, stage), do: stage in page.stages

  defp new_id, do: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
end
