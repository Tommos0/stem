defmodule VoiceAssistantWeb.AssistantController do
  @moduledoc """
  HTTP entry point for one conversational turn.

  `POST /api/round` accepts a multipart upload with:

    * `audio` — the recording (webm/opus from the browser)
    * `history` — optional JSON array of earlier turns, OpenAI message shape

  It responds with MP3 audio of the assistant's spoken reply, plus the
  transcript and reply text in the `x-transcript` and `x-reply` headers
  (URI-encoded) for display.
  """

  use VoiceAssistantWeb, :controller

  require Logger

  alias VoiceAssistant.Pipeline

  def round(conn, params) do
    with %Plug.Upload{path: path} <- params["audio"],
         {:ok, audio} <- File.read(path),
         {:ok, history} <- decode_history(params["history"]),
         {:ok, audio} <- non_empty(audio) do
      case Pipeline.run(audio, history: history) do
        {:ok, result} ->
          conn
          |> put_resp_content_type("audio/mpeg")
          |> put_resp_header("x-transcript", URI.encode(result.transcript))
          |> put_resp_header("x-reply", URI.encode(result.reply))
          |> send_resp(200, result.audio)

        {:error, reason} ->
          Logger.warning("voice pipeline failed: #{inspect(reason)}")

          conn
          |> put_status(:bad_gateway)
          |> json(%{error: error_message(reason)})
      end
    else
      {:error, :empty_audio} ->
        conn |> put_status(:bad_request) |> json(%{error: "the audio upload is empty"})

      {:error, :bad_history} ->
        conn |> put_status(:bad_request) |> json(%{error: "history must be a JSON array"})

      _missing_upload ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "send an audio file in the 'audio' field"})
    end
  end

  defp non_empty(<<>>), do: {:error, :empty_audio}
  defp non_empty(audio) when is_binary(audio), do: {:ok, audio}

  defp decode_history(nil), do: {:ok, []}
  defp decode_history(""), do: {:ok, []}

  defp decode_history(history) when is_list(history), do: {:ok, history}

  defp decode_history(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, history} when is_list(history) -> {:ok, history}
      _ -> {:error, :bad_history}
    end
  end

  defp decode_history(_other), do: {:error, :bad_history}

  defp error_message({:missing_api_key, env}) do
    "Voice provider is not configured: set the #{env} environment variable."
  end

  defp error_message({:http_error, status, _body}) do
    "A voice provider returned HTTP #{status}."
  end

  defp error_message({:unexpected_response, _body}) do
    "A voice provider returned an unexpected response."
  end

  defp error_message(:empty_reply), do: "The assistant returned an empty reply."

  defp error_message(reason), do: "Voice pipeline failed: #{inspect(reason)}"
end
