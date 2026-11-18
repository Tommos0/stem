defmodule VoiceAssistant.Speech.STT do
  @moduledoc """
  Speech-to-text provider behaviour.

  A provider turns recorded audio into text. Swap implementations through
  application config, for example:

      config :voice_assistant, :stt,
        provider: VoiceAssistant.Speech.STT.OpenAI,
        model: "whisper-1"

  Built-in providers:

    * `VoiceAssistant.Speech.STT.Groq` (default) — Groq's hosted Whisper
    * `VoiceAssistant.Speech.STT.OpenAI` — OpenAI transcription API
  """

  @doc """
  Transcribes `audio` (an encoded recording, e.g. webm/opus) into text.

  Options are provider-specific and must include `:api_key` unless the key
  is configured through the application environment.
  """
  @callback transcribe(audio :: binary(), opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}
end
