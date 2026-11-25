# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :voice_assistant,
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :voice_assistant, VoiceAssistantWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: VoiceAssistantWeb.ErrorHTML, json: VoiceAssistantWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: VoiceAssistant.PubSub,
  live_view: [signing_salt: "C48CpJFV"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  voice_assistant: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  voice_assistant: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# The audio path (XPORT-2, TURN-3, TURN-9). 16 kHz mono, 20 ms frames: one
# frame per voice-activity decision, five per socket frame.
config :voice_assistant, :voice,
  sample_rate: 16_000,
  frame_ms: 20,
  max_frame_ms: 100,
  idle_timeout_ms: 120_000,
  vad: [speech_threshold: 0.045, end_threshold: 0.02, silence_ms: 800, onset_confirm_ms: 120],
  # The gate against noise (TURN-10, TURN-11): the audio kept from before a
  # confirmed onset, and the least speech worth a request to a vendor.
  pre_roll_ms: 300,
  min_utterance_ms: 240,
  # How many lines of a call's log the page keeps (LOG-6).
  call_log_lines: 500

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
