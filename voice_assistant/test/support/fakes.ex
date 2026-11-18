defmodule VoiceAssistant.Fakes do
  @moduledoc false
  # Deterministic provider implementations used by the test suite.

  defmodule STT do
    @behaviour VoiceAssistant.Speech.STT

    @impl true
    def transcribe(audio, opts) do
      send(self(), {:stt_call, audio, opts})
      {:ok, Keyword.get(opts, :text, "what is the meaning of life")}
    end
  end

  defmodule LLM do
    @behaviour VoiceAssistant.Chat.LLM

    @impl true
    def reply(messages, opts) do
      send(self(), {:llm_call, messages, opts})
      {:ok, Keyword.get(opts, :text, "Forty two.")}
    end
  end

  defmodule TTS do
    @behaviour VoiceAssistant.Speech.TTS

    @impl true
    def synthesize(text, opts) do
      send(self(), {:tts_call, text, opts})
      {:ok, <<"fake-mp3-audio">>}
    end
  end

  defmodule ErrorLLM do
    @behaviour VoiceAssistant.Chat.LLM

    @impl true
    def reply(_messages, _opts), do: {:error, {:http_error, 429, "rate limited"}}
  end
end
