defmodule VoiceAssistant.Providers do
  @moduledoc """
  The providers, and each stage's settings (PROV-1, PROV-6, PROV-7).

  A stage names its provider in configuration, so pointing speech to text at
  another vendor, another model or another account is a configuration change and
  not a code change. The pipeline asks this module for a stage's module and its
  settings, and never names a vendor itself (PROV-1).

  A stage's settings are its provider's own defaults, under whatever is
  configured for the stage, under its `:options` — so a provider can be given an
  option the pipeline knows nothing about without a new configuration key.
  """

  @stages [:stt, :llm, :tts]

  # The vendor a stage uses when configuration names none (PROV-6). Its model
  # and URL are that provider's own defaults.
  @builtin %{stt: VoiceAssistant.Speech.STT.Groq}

  @doc "A stage's provider module (PROV-1, PROV-6)."
  @spec provider(atom()) :: module()
  def provider(stage) when stage in @stages, do: stage |> settings() |> Keyword.fetch!(:provider)

  @doc "A stage's settings: its provider's defaults under what is configured (PROV-6)."
  @spec settings(atom()) :: keyword()
  def settings(stage) when stage in @stages do
    configured = Application.get_env(:voice_assistant, stage) || []

    configured
    |> provider_module(stage)
    |> provider_defaults()
    |> Keyword.merge(configured)
    |> Keyword.merge(Keyword.get(configured, :options, []))
  end

  @doc """
  The key a stage sends with (PROV-7).

  A stage without one is an error naming the stage and where its key comes
  from, never a raise: a call with no key is a call that says so.
  """
  @spec key(atom(), keyword() | nil) :: {:ok, String.t()} | {:error, String.t()}
  def key(stage, settings \\ nil) when stage in @stages do
    case settings |> Kernel.||(settings(stage)) |> Keyword.get(:api_key) do
      key when is_binary(key) and key != "" ->
        {:ok, key}

      _ ->
        {:error,
         "the :#{stage} stage has no key: set :api_key under config :voice_assistant, " <>
           ":#{stage}, which config/runtime.exs reads from the environment"}
    end
  end

  defp provider_module(configured, stage),
    do: Keyword.get(configured, :provider) || Map.get(@builtin, stage)

  defp provider_defaults(nil), do: []

  defp provider_defaults(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :defaults, 0),
      do: module.defaults(),
      else: []
  end
end
