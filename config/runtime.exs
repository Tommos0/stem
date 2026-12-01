import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/voice_assistant start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :voice_assistant, VoiceAssistantWeb.Endpoint, server: true
end

# The port is the environment's when it names one, and otherwise the
# environment's own configuration: dev.exs binds 127.0.0.1:4010 and the README
# tells you to open that, so a default here would quietly move the dev server to
# another port than the one that is documented.
if port = System.get_env("PORT") do
  config :voice_assistant, VoiceAssistantWeb.Endpoint, http: [port: String.to_integer(port)]
end

# Which vendor and model a stage uses is configuration (PROV-6); a key is
# environment and never code, and without one the stage fails its utterance
# with a message naming it rather than crashing (PROV-7).
#
# Speech to text is the local service's parakeet transducer (PROV-15), which
# reads no key and is handed no proxy (PROV-13): nothing about it is environment
# beyond SHERPA_URL below. The model, the address and the pacing of a hypothesis
# are the provider's own defaults (SHERPA-6, SHERPA-7); point the stage at
# `VoiceAssistant.Speech.STT.Groq` and add `api_key: System.get_env("GROQ_API_KEY")`
# to have a vendor transcribe instead.
config :voice_assistant, :stt, provider: VoiceAssistant.Speech.STT.Sherpa

# The model is configured the same way, and the environment names it when it has
# a preference (OPENROUTER_MODEL); without one the provider's own default
# answers, so a stage with no model named is not a stage with no model.
model = System.get_env("OPENROUTER_MODEL")

config :voice_assistant,
       :llm,
       [
         provider: VoiceAssistant.Chat.LLM.OpenRouter,
         api_key: System.get_env("OPENROUTER_API_KEY")
       ] ++ if(model, do: [model: model], else: [])

# Synthesis is configured the same way, with the voice it speaks in: which
# vendor, which model and which voice a stage uses is configuration (PROV-6).
# It is the local service's voices by default too (PROV-15), and with no `:voice`
# named the service speaks in its own (SHERPA-4) — the voice this machine has is
# environment (`SHERPA_VOICES`, and what the lab offers), not code. Point the
# stage at `VoiceAssistant.Speech.TTS.Groq` with its model, voice and key
# (`GROQ_API_KEY`) to have a vendor speak instead.
config :voice_assistant, :tts, provider: VoiceAssistant.Speech.TTS.Sherpa

# The local voice (PIPER-7): where the Piper service runs, which is environment
# and not code, as a key is. Nothing else about it is configuration — it has no
# vendor and no key to authorise with (PROV-13).
config :voice_assistant, :piper, url: System.get_env("PIPER_URL", "http://127.0.0.1:5000")

# The local speech service (SHERPA-2, SHERPA-8): where it answers and where the
# models it was installed with live — environment and not code, as a key is. It
# has no vendor and no key to authorise with (PROV-13).
config :voice_assistant,
       :sherpa,
       url: System.get_env("SHERPA_URL", "http://127.0.0.1:5001"),
       model_dir: System.get_env("SHERPA_MODEL_DIR")

# And which voices this machine has installed (PIPER-9, SHERPA-15), which the lab
# offers instead of a list of its own: a voice the service does not have is a
# page that fails its call rather than its picker (LAB-7). Nothing named is no
# change.
installed =
  fn variable ->
    case System.get_env(variable) do
      nil ->
        nil

      "" ->
        nil

      voices ->
        voices |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    end
  end

piper_voices = installed.("PIPER_VOICES")
sherpa_voices = installed.("SHERPA_VOICES")

if piper_voices != nil or sherpa_voices != nil do
  lab = Application.get_env(:voice_assistant, :lab, [])
  vendors = Keyword.get(lab, :vendors, %{})

  tts =
    Enum.map(Map.get(vendors, :tts, []), fn
      %{provider: VoiceAssistant.Speech.TTS.Piper} = vendor when piper_voices != nil ->
        %{vendor | models: piper_voices, voices: piper_voices}

      %{provider: VoiceAssistant.Speech.TTS.Sherpa} = vendor when sherpa_voices != nil ->
        %{vendor | models: sherpa_voices, voices: sherpa_voices}

      vendor ->
        vendor
    end)

  config :voice_assistant, :lab, Keyword.put(lab, :vendors, Map.put(vendors, :tts, tts))
end

# Elia's address and its token (ELIA-5, ELIA-8): the token is environment and
# never code, and the address is the environment's when it names one. This
# machine's Elia runs on its own development port, which is where the default
# points. No token is a tool that reaches Elia and is refused, which is what a
# token is for — and Elia is not proxied, since it is a service beside us and not
# something the environment's proxy reaches (PIPER-7).
config :voice_assistant, :tools,
  elia_url: System.get_env("ELIA_URL", "http://localhost:7000/api/elia"),
  elia_token: System.get_env("ELIA_TOKEN")

# Which origins may frame a page (EMBED-2): Elia's own page puts a call panel of
# Stem's in a frame, and Phoenix' default policy refuses every frame but its own
# (EMBED-1). The list is the environment's, comma-separated, and Elia's page is
# the default; an empty value is a page nothing but Stem itself may frame. It is
# an origin and not a secret, so it lives here rather than with the keys.
config :voice_assistant,
  frame_ancestors:
    System.get_env("FRAME_ANCESTORS", "https://elia.wolk.run")
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))

# A stage's request goes through the proxy the environment names, when it names
# one (PROV-10): Req and Finch do not read those variables themselves, so
# without this a network behind a proxy fails every stage on name resolution.
config :voice_assistant, :req_options, VoiceAssistant.Providers.req_options()

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :voice_assistant, VoiceAssistantWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/voice_assistant_web/router\.ex$",
        ~r"lib/voice_assistant_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :voice_assistant, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :voice_assistant, VoiceAssistantWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :voice_assistant, VoiceAssistantWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :voice_assistant, VoiceAssistantWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
