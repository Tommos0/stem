defmodule VoiceAssistant.Pipeline do
  @moduledoc """
  One conversational turn: speech in, speech out.

      audio -> STT -> LLM -> TTS -> audio

  Each stage's provider is resolved from application config, so the pipeline
  itself never references a specific vendor.
  """

  alias VoiceAssistant.Providers

  @type result :: %{
          transcript: String.t(),
          reply: String.t(),
          audio: binary()
        }

  @doc """
  Runs a full turn over `audio`.

  Options:

    * `:history` — earlier turns as OpenAI-style messages, oldest first
    * any stage option, which overrides the configured value for that stage
      (for example `api_key:` in tests)

  Returns the transcript, the assistant's reply text and the spoken audio.
  """
  @spec run(binary(), keyword()) :: {:ok, result()} | {:error, term()}
  def run(audio, opts \\ []) when is_binary(audio) do
    stt_opts = stage_opts(:stt, opts)
    llm_opts = stage_opts(:llm, opts)
    tts_opts = stage_opts(:tts, opts)

    history = Keyword.get(opts, :history, [])

    with {:ok, transcript} <- transcribe(stt_opts[:provider], audio, stt_opts),
         {:ok, reply} <- chat(llm_opts[:provider], transcript, history, llm_opts),
         {:ok, spoken} <- speak(tts_opts[:provider], reply, tts_opts) do
      {:ok, %{transcript: transcript, reply: reply, audio: spoken}}
    end
  end

  defp stage_opts(stage, opts) do
    Keyword.merge(Providers.config(stage), Keyword.drop(opts, [:history]))
  end

  defp transcribe(provider, audio, opts) do
    case provider.transcribe(audio, Keyword.drop(opts, [:provider])) do
      {:ok, text} when is_binary(text) -> {:ok, text}
      {:error, _} = error -> error
      other -> {:error, {:bad_provider_response, other}}
    end
  end

  defp chat(provider, transcript, history, opts) do
    messages =
      trim_history(history, opts) ++ [%{"role" => "user", "content" => transcript}]

    messages =
      case Keyword.get(opts, :system_prompt) do
        nil -> messages
        prompt -> [%{"role" => "system", "content" => prompt} | messages]
      end

    case provider.reply(messages, Keyword.drop(opts, [:provider, :system_prompt])) do
      {:ok, text} when is_binary(text) and text != "" -> {:ok, text}
      {:ok, ""} -> {:error, :empty_reply}
      {:error, _} = error -> error
      other -> {:error, {:bad_provider_response, other}}
    end
  end

  defp speak(provider, reply, opts) do
    case provider.synthesize(reply, Keyword.drop(opts, [:provider])) do
      {:ok, audio} when is_binary(audio) and audio != "" -> {:ok, audio}
      {:ok, _empty} -> {:error, :empty_audio}
      {:error, _} = error -> error
      other -> {:error, {:bad_provider_response, other}}
    end
  end

  defp trim_history(history, opts) do
    max = Keyword.get(opts, :max_history, 20)

    case is_integer(max) and max > 0 and length(history) > max do
      true -> Enum.take(history, -max)
      false -> history
    end
  end
end
