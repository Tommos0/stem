defmodule VoiceAssistant.Speech.TTS.OpenAI do
  @moduledoc """
  Text-to-speech through OpenAI's speech endpoint.

  Returns MP3 bytes by default. Requires `OPENAI_API_KEY` (or `api_key:` in
  the options).
  """

  @behaviour VoiceAssistant.Speech.TTS

  alias VoiceAssistant.Providers

  @default_url "https://api.openai.com/v1/audio/speech"
  @default_model "gpt-4o-mini-tts"
  @default_voice "alloy"

  @allowed_formats ~w(mp3 opus aac flac wav pcm)

  @impl true
  def synthesize(text, opts \\ []) when is_binary(text) do
    with {:ok, request} <- build_request(text, opts) do
      case Req.request(request) do
        {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) ->
          {:ok, body}

        {:ok, %Req.Response{status: status, body: body}} ->
          {:error, {:http_error, status, body}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc false
  @spec build_request(String.t(), keyword()) :: {:ok, Req.Request.t()} | {:error, term()}
  def build_request(text, opts) do
    with {:ok, api_key} <- Providers.api_key(opts, "OPENAI_API_KEY", :openai_api_key) do
      format = format(opts)

      request =
        Req.new(
          Keyword.merge(
            [
              url: Keyword.get(opts, :url, @default_url),
              retry: Keyword.get(opts, :retry, false),
              headers: [{"authorization", "Bearer #{api_key}"}],
              json: %{
                model: Keyword.get(opts, :model, @default_model),
                voice: Keyword.get(opts, :voice, @default_voice),
                input: text,
                response_format: format,
                speed: Keyword.get(opts, :speed, 1.0)
              }
            ],
            test_options(opts)
          )
        )

      {:ok, request}
    end
  end

  defp format(opts) do
    case Keyword.get(opts, :format, "mp3") do
      format when format in @allowed_formats -> format
      other -> raise ArgumentError, "unsupported OpenAI TTS format #{inspect(other)}"
    end
  end

  defp test_options(opts) do
    case Keyword.get(opts, :plug) do
      nil -> []
      plug -> [plug: plug]
    end
  end
end
