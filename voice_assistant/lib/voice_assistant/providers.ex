defmodule VoiceAssistant.Providers do
  @moduledoc """
  Resolves the configured provider modules and their settings.

  Each pipeline stage has a config entry holding the provider module and its
  options, for example:

      config :voice_assistant, :stt,
        provider: VoiceAssistant.Speech.STT.Groq,
        model: "whisper-large-v3-turbo"

  The provider module is resolved with `provider/1`; everything else in the
  keyword list is passed to the provider as options.
  """

  @stages [:stt, :llm, :tts]

  @spec stages() :: [atom()]
  def stages, do: @stages

  @doc "Returns the raw configuration for a pipeline stage."
  @spec config(atom()) :: keyword()
  def config(stage) when stage in @stages do
    Application.get_env(:voice_assistant, stage, [])
  end

  @doc "Returns the module configured for a pipeline stage."
  @spec provider(atom()) :: module()
  def provider(stage) when stage in @stages do
    case Keyword.fetch!(config(stage), :provider) do
      module when is_atom(module) and not is_nil(module) -> module
      other -> raise ArgumentError, "invalid provider #{inspect(other)} for #{inspect(stage)}"
    end
  end

  @doc """
  Looks up an API key from the call options first, then from the application
  environment under `config_key`.
  """
  @spec api_key(keyword(), String.t(), atom()) :: {:ok, String.t()} | {:error, term()}
  def api_key(opts, env_name, config_key) do
    case Keyword.get(opts, :api_key) || Application.get_env(:voice_assistant, config_key) do
      nil -> {:error, {:missing_api_key, env_name}}
      "" -> {:error, {:missing_api_key, env_name}}
      key -> {:ok, key}
    end
  end
end
