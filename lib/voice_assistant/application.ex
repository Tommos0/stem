defmodule VoiceAssistant.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      VoiceAssistantWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:voice_assistant, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: VoiceAssistant.PubSub},
      # The call registry and supervisor: one temporary process per call
      # (SESS-1, SESS-2).
      {Registry, keys: :unique, name: VoiceAssistant.CallRegistry},
      # The watches a session keeps on the chat it asked (MON-2): registered by
      # session, supervised apart from the calls, so a call's end leaves one
      # running.
      {Registry, keys: :unique, name: VoiceAssistant.WatchRegistry},
      {DynamicSupervisor, name: VoiceAssistant.WatchSupervisor, strategy: :one_for_one},
      {DynamicSupervisor, name: VoiceAssistant.CallSupervisor, strategy: :one_for_one},
      # Start a worker by calling: VoiceAssistant.Worker.start_link(arg)
      # {VoiceAssistant.Worker, arg},
      # Start to serve requests, typically the last entry
      VoiceAssistantWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options

    opts = [strategy: :one_for_one, name: VoiceAssistant.Supervisor]

    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    VoiceAssistantWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
