defmodule VoiceAssistant.Speech.STT.OpenAI do
  @moduledoc """
  Speech-to-text through OpenAI's transcription endpoint.

  Requires `OPENAI_API_KEY` (or `api_key:` in the options).
  """

  @behaviour VoiceAssistant.Speech.STT

  alias VoiceAssistant.Providers

  @default_url "https://api.openai.com/v1/audio/transcriptions"
  @default_model "whisper-1"

  @impl true
  def transcribe(audio, opts \\ []) when is_binary(audio) do
    with {:ok, request} <- build_request(audio, opts) do
      case Req.request(request) do
        {:ok, %Req.Response{status: 200, body: %{"text" => text}}} ->
          {:ok, String.trim(text)}

        {:ok, %Req.Response{status: status, body: body}} ->
          {:error, {:http_error, status, body}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc false
  @spec build_request(binary(), keyword()) :: {:ok, Req.Request.t()} | {:error, term()}
  def build_request(audio, opts) do
    with {:ok, api_key} <- Providers.api_key(opts, "OPENAI_API_KEY", :openai_api_key) do
      request =
        Req.new(
          Keyword.merge(
            [
              url: Keyword.get(opts, :url, @default_url),
              retry: Keyword.get(opts, :retry, false),
              headers: [{"authorization", "Bearer #{api_key}"}],
              form_multipart: [
                file: {audio, filename: Keyword.get(opts, :filename, "audio.webm")},
                model: Keyword.get(opts, :model, @default_model),
                response_format: "json"
              ]
            ],
            test_options(opts)
          )
        )

      {:ok, request}
    end
  end

  defp test_options(opts) do
    case Keyword.get(opts, :plug) do
      nil -> []
      plug -> [plug: plug]
    end
  end
end
