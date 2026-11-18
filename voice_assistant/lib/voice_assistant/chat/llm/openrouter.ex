defmodule VoiceAssistant.Chat.LLM.OpenRouter do
  @moduledoc """
  Chat completions through OpenRouter.

  OpenRouter is a single gateway to many models — any model slug it supports
  works here, so the assistant's brain is swappable without changing code.

  Requires `OPENROUTER_API_KEY` (or `api_key:` in the options). The optional
  `OPENROUTER_SITE_URL` and `OPENROUTER_APP_NAME` environment variables are
  sent as attribution headers.
  """

  @behaviour VoiceAssistant.Chat.LLM

  alias VoiceAssistant.Providers

  @default_url "https://openrouter.ai/api/v1/chat/completions"
  @default_model "openai/gpt-4o-mini"

  @impl true
  def reply(messages, opts \\ []) when is_list(messages) do
    with {:ok, request} <- build_request(messages, opts) do
      case Req.request(request) do
        {:ok,
         %Req.Response{
           status: 200,
           body: %{"choices" => [%{"message" => %{"content" => content}} | _]}
         }}
        when is_binary(content) ->
          {:ok, String.trim(content)}

        {:ok, %Req.Response{status: 200, body: body}} ->
          {:error, {:unexpected_response, body}}

        {:ok, %Req.Response{status: status, body: body}} ->
          {:error, {:http_error, status, body}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc false
  @spec build_request([map()], keyword()) :: {:ok, Req.Request.t()} | {:error, term()}
  def build_request(messages, opts) do
    with {:ok, api_key} <- Providers.api_key(opts, "OPENROUTER_API_KEY", :openrouter_api_key) do
      request =
        Req.new(
          Keyword.merge(
            [
              url: Keyword.get(opts, :url, @default_url),
              retry: Keyword.get(opts, :retry, false),
              headers: [{"authorization", "Bearer #{api_key}"} | attribution_headers()],
              json: %{
                model: Keyword.get(opts, :model, @default_model),
                messages: messages,
                max_tokens: Keyword.get(opts, :max_tokens, 1024),
                temperature: Keyword.get(opts, :temperature, 0.7)
              }
            ],
            test_options(opts)
          )
        )

      {:ok, request}
    end
  end

  defp attribution_headers do
    [
      {"http-referer", Application.get_env(:voice_assistant, :openrouter_site_url)},
      {"x-title", Application.get_env(:voice_assistant, :openrouter_app_name)}
    ]
    |> Enum.reject(fn {_name, value} -> is_nil(value) end)
  end

  defp test_options(opts) do
    case Keyword.get(opts, :plug) do
      nil -> []
      plug -> [plug: plug]
    end
  end
end
