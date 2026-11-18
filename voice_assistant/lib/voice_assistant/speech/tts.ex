defmodule VoiceAssistant.Speech.TTS do
  @moduledoc """
  Text-to-speech provider behaviour.

  A provider turns the assistant's reply text into encoded audio that the
  browser can play (MP3 by default). Swap implementations through
  application config, for example:

      config :voice_assistant, :tts,
        provider: VoiceAssistant.Speech.TTS.OpenAI,
        model: "gpt-4o-mini-tts",
        voice: "alloy"

  Built-in providers:

    * `VoiceAssistant.Speech.TTS.OpenAI` (default) — OpenAI speech API
  """

  @doc """
  Synthesizes `text` into audio bytes.

  Options are provider-specific and must include `:api_key` unless the key
  is configured through the application environment.
  """
  @callback synthesize(text :: String.t(), opts :: keyword()) ::
              {:ok, binary()} | {:error, term()}
end
