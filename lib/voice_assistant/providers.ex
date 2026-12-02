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

  # The provider a stage uses when configuration names none (PROV-6), which is
  # what the tree ships pointed at each stage (PROV-15): speech in and out are
  # the local speech service's recogniser and voices, and the model is the
  # vendor's. A provider's own defaults supply its address, model and voice.
  @builtin %{
    stt: VoiceAssistant.Speech.STT.Sherpa,
    llm: VoiceAssistant.Chat.LLM.OpenRouter,
    tts: VoiceAssistant.Speech.TTS.Sherpa
  }

  @doc "A stage's provider module (PROV-1, PROV-6)."
  @spec provider(atom()) :: module()
  def provider(stage) when stage in @stages, do: stage |> settings() |> Keyword.fetch!(:provider)

  @doc "A stage's settings: its provider's defaults under what is configured (PROV-6)."
  @spec settings(atom()) :: keyword()
  def settings(stage) when stage in @stages do
    configured = configured(stage)

    configured
    |> provider_module(stage)
    |> provider_defaults()
    |> Keyword.merge(configured)
    |> Keyword.merge(Keyword.get(configured, :options, []))
  end

  @doc """
  A stage's settings for the provider it is pointed at (PROV-14).

  A stage run with another provider than the one configuration gives it — a lab
  page's choice, say — is built from that provider's own defaults under the
  stage's `:options`, because the configured vendor's address, key, model and
  voice are that vendor's own and reach no other: a local service is reached at
  its own address and with no key at all. Pointed at the provider it is
  configured with, or at none, the stage is given its configuration as it
  stands (`settings/1`).
  """
  @spec settings(atom(), module() | nil) :: keyword()
  def settings(stage, provider) when stage in @stages and is_atom(provider) do
    configured = configured(stage)

    if provider in [nil, provider_module(configured, stage)],
      do: settings(stage),
      else: provider_defaults(provider) |> Keyword.merge(Keyword.get(configured, :options, []))
  end

  # Which setting holds which stage's budget (LAT-4, LAT-9).
  @budget_keys %{stt: :stt_budget_ms, llm: :llm_budget_ms, tts: :tts_budget_ms}

  @doc """
  The budget a stage is held to, as its own provider declares it (LAT-9).

  The share travels with the provider and not with the machine, so a call is
  held to the number of the stage it actually runs. A provider that declares
  none has no budget, which is `[]`: a stage cannot be over a share nobody
  named.
  """
  @spec budget(atom()) :: keyword()
  def budget(stage) when stage in @stages, do: budget(stage, provider(stage))

  @doc """
  The budget a stage is held to when it is pointed at `provider` (LAT-9).

  `nil` is the provider configuration gives the stage, which is `budget/1`
  (PROV-14).
  """
  @spec budget(atom(), module() | nil) :: keyword()
  def budget(stage, nil), do: budget(stage)

  def budget(stage, provider) when stage in @stages and is_atom(provider) do
    if Code.ensure_loaded?(provider) and function_exported?(provider, :budget, 0),
      do: Keyword.take(provider.budget(), [Map.fetch!(@budget_keys, stage)]),
      else: []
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

  @doc """
  The request options a stage needs to reach its vendor (PROV-10).

  The HTTP client does not read the proxy variables itself, so a request that
  has to go through one — a chat's proxy, a corporate network — dies on name
  resolution unless the proxy is handed to it. `https_proxy` is what a call to an
  `https` vendor wants, `http_proxy` the fallback; a value that is not a URL is
  no proxy rather than a crash.
  """
  @spec req_options() :: keyword()
  def req_options do
    req_options(System.get_env("https_proxy") || System.get_env("http_proxy"))
  end

  @spec req_options(String.t() | nil) :: keyword()
  def req_options(nil), do: []
  def req_options(""), do: []

  def req_options(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port} = uri
      when scheme in ["http", "https"] and is_binary(host) and is_integer(port) ->
        # Mint takes the proxy as a connection option, which Req calls `:conn_opts`.
        conn_opts =
          [proxy: {scheme |> String.to_existing_atom(), host, port, []}]
          |> with_proxy_authorization(uri.userinfo)

        [finch: [conn_opts: conn_opts]]

      _ ->
        []
    end
  end

  defp with_proxy_authorization(conn_opts, nil), do: conn_opts

  defp with_proxy_authorization(conn_opts, userinfo) do
    headers = [{"proxy-authorization", "Basic " <> Base.encode64(userinfo)}]
    Keyword.put(conn_opts, :proxy_headers, headers)
  end

  defp configured(stage), do: Application.get_env(:voice_assistant, stage) || []

  defp provider_module(configured, stage),
    do: Keyword.get(configured, :provider) || Map.get(@builtin, stage)

  defp provider_defaults(nil), do: []

  defp provider_defaults(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :defaults, 0),
      do: module.defaults(),
      else: []
  end
end
