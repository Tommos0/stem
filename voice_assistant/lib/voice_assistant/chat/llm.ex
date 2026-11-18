defmodule VoiceAssistant.Chat.LLM do
  @moduledoc """
  Chat provider behaviour.

  A provider takes the conversation as OpenAI-style messages
  (`[%{"role" => "user", "content" => "..."}]`) and returns the assistant's
  next reply as plain text. Swap implementations through application config,
  for example:

      config :voice_assistant, :llm,
        provider: VoiceAssistant.Chat.LLM.OpenRouter,
        model: "anthropic/claude-3.5-sonnet"

  Built-in providers:

    * `VoiceAssistant.Chat.LLM.OpenRouter` (default) — any OpenRouter model
  """

  @doc """
  Returns the assistant's reply to `messages`.

  Options are provider-specific and must include `:api_key` unless the key
  is configured through the application environment.
  """
  @callback reply(messages :: [map()], opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}
end
