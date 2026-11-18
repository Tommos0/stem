defmodule VoiceAssistant.Speech.STT.Groq do
  @moduledoc """
  Speech-to-text through Groq's OpenAI-compatible transcription endpoint.

  Groq hosts Whisper with a generous free tier and very low latency, which
  makes `whisper-large-v3-turbo` a good default for conversation.

  Requires `GROQ_API_KEY` (or `api_key:` in the options).
  """

  @behaviour VoiceAssistant.Speech.STT

  alias VoiceAssistant.Providers

  @default_url "https://api.groq.com/openai/v1/audio/transcriptions"
  @default_model "whisper-large-v3-turbo"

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
    with {:ok, api_key} <- Providers.api_key(opts, "GROQ_API_KEY", :groq_api_key) do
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
