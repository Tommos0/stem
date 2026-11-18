# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :voice_assistant,
  generators: [timestamp_type: :utc_datetime]

# Voice pipeline providers. Every stage is a behaviour, so any of these can
# be swapped for another module without changing the pipeline or the web layer.
# Values here are defaults; config/runtime.exs overrides them from environment
# variables, and a call can override them per stage.
config :voice_assistant,
  stt: [
    # VoiceAssistant.Speech.STT.Groq or VoiceAssistant.Speech.STT.OpenAI
    provider: VoiceAssistant.Speech.STT.Groq,
    model: "whisper-large-v3-turbo"
  ],
  llm: [
    provider: VoiceAssistant.Chat.LLM.OpenRouter,
    model: "openai/gpt-4o-mini",
    max_history: 20,
    system_prompt:
      "You are a friendly voice assistant. Your replies are read aloud, " <>
        "so keep them short, natural and conversational. Avoid markdown, " <>
        "lists and emoji."
  ],
  tts: [
    # VoiceAssistant.Speech.TTS.OpenAI
    provider: VoiceAssistant.Speech.TTS.OpenAI,
    model: "gpt-4o-mini-tts",
    voice: "alloy"
  ]

# Configure the endpoint
config :voice_assistant, VoiceAssistantWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: VoiceAssistantWeb.ErrorHTML, json: VoiceAssistantWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: VoiceAssistant.PubSub,
  live_view: [signing_salt: "mXBkkiFs"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
