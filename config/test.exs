import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :voice_assistant, VoiceAssistantWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("TEST_PORT", "4012"))],
  secret_key_base: "9PzWdohYJnw3XOuuAxkmo5O2I9Srj4uyAh/nW8Yldhcbdy/e0fnL169FO39cy/Sz",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# The tests speak in milliseconds: a short silence window and no idle timeout
# to trip over (TURN-3, TURN-9). The detector is the level-based one and not the
# local service's silero (SHERPA-16): the suite has no service and reaches no
# network (HARNESS-5), so its two thresholds are levels and travel with it
# (SHERPA-10).
config :voice_assistant, :voice,
  sample_rate: 16_000,
  frame_ms: 20,
  idle_timeout_ms: 60_000,
  vad: [
    provider: VoiceAssistant.VAD.Energy,
    speech_threshold: 0.045,
    end_threshold: 0.02,
    silence_ms: 100,
    onset_confirm_ms: 40
  ],
  pre_roll_ms: 60,
  min_utterance_ms: 40,
  hold_ms: 200

# The sessions are written to a directory of this run's own, so no test reads or
# writes the user's own data directory and the list starts empty (SESS-9).
config :voice_assistant,
  data_dir: Path.expand("../tmp/sessions-#{System.system_time(:millisecond)}", __DIR__),
  context_limit_turns: 20

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
