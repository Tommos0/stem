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
  # The lead a run of outbound frames is written with (XPORT-9): more than the
  # jitter one frame interval carries, and inside `:barge_in_silence_ms` (LAT-2),
  # so a reply's audio is continuous without a barge-in being late to go quiet.
  playout_lead_ms: 60,
  max_frame_ms: 100,
  idle_timeout_ms: 120_000,
  # The window that ends an utterance is longer than a pause a speaker leaves
  # inside a sentence (TURN-3). The detector is the local speech service's
  # (SHERPA-16), which scores the audio with silero, so its two thresholds are
  # scores between 0 and 1 and not levels: pointing this stage back at
  # `VoiceAssistant.VAD.Energy` puts that detector's level thresholds back with
  # it (SHERPA-10).
  vad: [speech_threshold: 0.5, end_threshold: 0.35, silence_ms: 1200, onset_confirm_ms: 120],
  # The gate against the call's own playout (TURN-14 to TURN-18): how long the
  # reference of what was played is kept, the echo ratio assumed until one has
  # been measured, and how far above the estimate a frame has to be to be the
  # user's rather than the assistant's own audio.
  echo: [echo_window_ms: 400, echo_ratio_max: 1.0, echo_margin: 2.0],
  # The gate against noise (TURN-10, TURN-11): the audio kept from before a
  # confirmed onset, and the least speech worth a request to a vendor.
  pre_roll_ms: 300,
  min_utterance_ms: 240,
  # And the audio held in front of it between two utterances (TURN-12).
  hold_ms: 1000,
  # How many lines of a call's log the page keeps (LOG-6).
  call_log_lines: 500,
  # How much of an utterance's audio a page's capture carries (LAB-17). Fifteen
  # seconds is longer than any utterance worth transcribing, and it bounds the
  # control message a capture is sent in — the audio is base64 in JSON and not
  # a frame, which only a page that runs synthesis is written (LAB-4, LAB-15).
  capture_max_ms: 15_000,
  # How much of a call's inbound audio one level sample covers, and how the trace
  # page places it (LAB-24).
  trace_sample_ms: 100,
  # How many level samples a page keeps (LAB-26).
  trace_samples: 500,
  # What the assistant is told it is, which is the first message of every turn's
  # request (PIPE-9).
  system_prompt:
    "You are a voice assistant: everything you say is spoken aloud. Answer in one " <>
      "or two short sentences of plain spoken language, and leave out what can " <>
      "only be read: no file paths, no code, no commands, no URLs, no hashes or " <>
      "other long identifiers. Name a thing in words instead.",
  # What the assistant says when a stage failed (PIPE-7).
  stage_failed_text: "Sorry, something went wrong. Please say that again.",
  # The length a clause may reach before it is cut at its last comma, or at its
  # last word boundary when it has no comma (PIPE-10). A sentence that ends
  # inside this length ends the clause there, which is the boundary a voice
  # wants; this is the length at which that preference is given up.
  #
  # It is a latency parameter, not a style one: the first clause is what LAT-1
  # waits for, and a sentence is not finished until it is finished. Measured
  # live against OpenRouter and Groq with `dev/probe_reply.exs` (a script that
  # uses the network and the keys and takes CLAUSE_MAX_CHARS):
  #
  #   max   first token   clause handed over   first audio   synthesis first frame
  #    30        841 ms              891 ms      1142 ms                 251 ms
  #    40        774 ms              823 ms      1089 ms                 266 ms
  #    60        763 ms              850 ms      1112 ms                 262 ms
  #    80        876 ms             1141 ms      1410 ms                 269 ms
  #   100        808 ms              956 ms      1243 ms                 287 ms
  #
  # The model's first token is most of that, and the clause length moves the
  # total by little: the first delta carries a sentence's opening in one piece,
  # so the cut lands within a few hundred milliseconds of the first token at any
  # of these lengths. 80 is chosen because an ordinary sentence runs 60 to 100
  # characters — at 60 the fallback to a word boundary still cuts into a
  # sentence often, at 80 it rarely does — and because the worst first audio
  # measured here, 1410 ms, is inside LAT-1's 1500 ms.
  #
  # The silence between two clauses does not bound this: the socket writes a
  # clause out at the rate it plays, so a clause's audio runs ahead of the
  # playout and the next clause is synthesized behind it. What this bounds is
  # the first clause — LAT-1's first audio — and with a local voice that is its
  # synthesis at the voice's own rate, about 550 ms at this length.
  clause_max_chars: 80,
  # The shortest clause a comma may end (PIPE-10). Shorter than this the cut
  # falls at a word boundary instead, so a reply that opens with "Ja," or
  # "Nou, " is one clause and not an interjection with a sentence end after it.
  # Where a clause is cut, never how long one may be: no latency is spent here.
  clause_min_chars: 16,
  # The longest silence allowed between two clauses of one reply (LAT-3).
  clause_gap_ms: 500,
  # The phrases that turn a call's silence mode on (ASYNC-11, ASYNC-12): found
  # as whole words, case-insensitively, in what the user said or typed. Dutch
  # and English, since a call is spoken in either.
  quiet_phrases: [
    "stil",
    "stil ff",
    "wees stil",
    "hou je stil",
    "even stil",
    "stop maar",
    "quiet",
    "be quiet",
    "stay quiet"
  ],
  # One orchestrator decides what is presented (`specs/orchestrator.md`, ORC):
  # when the call is free and a background result or a watch event is pending,
  # the call's own model is asked once what to say now. How long its decision
  # is waited for before the oldest event, else the oldest result, is presented
  # anyway (ORC-9). The request is not on the path from the user's speech to the
  # first audio (LAT-1) — it is made only while nobody speaks and is cancelled
  # the moment someone does (ORC-7) — so this bounds how late a result is
  # spoken, not how fast a reply is; a short JSON answer takes a vendor about a
  # second.
  orchestrator_timeout_ms: 4_000,
  # How many pending things one request's snapshot lists, oldest first, and how
  # much of each text — and of the last user turn and reply — it carries
  # (ORC-3): the snapshot is tokens on every opportunity, and the start of a
  # result is what says what it is about.
  orchestrator_max_items: 5,
  orchestrator_text_chars: 400,
  # What the model is told it decides (ORC-4): what to tell the user now, of the
  # pending things listed, several together when they belong together, nothing
  # yet being a valid answer, and the JSON it answers in.
  orchestrator_prompt: """
  You decide what a voice assistant tells its user now. The user is not \
  speaking and the assistant is not speaking. The snapshot lists things that \
  are waiting to be told — results of background tasks and news from a \
  watched chat — with how long each has waited, and what the user and the \
  assistant last said. Choose which of them to tell the user now. Several may \
  be told together when they belong together. Telling nothing yet is a valid \
  answer: what is not told now is told later. Answer with JSON only, of the \
  shape {"present": [ids], "reason": "one short sentence"}, naming only ids \
  from the snapshot.\
  """

# Each stage's own budget for LAT-4 is the share its own provider declares,
# so it travels with the provider a stage is pointed at rather than with the
# machine (LAT-9): `lib/voice_assistant/providers.ex` reads them, and
# `specs/latency.md` says what each number is sized on. Naming
# `:stt_budget_ms`, `:llm_budget_ms` or `:tts_budget_ms` here replaces one for
# the whole machine.

# The tools a call offers the model, and the grant that decides which (TOOL-1,
# TOOL-2). The grant is the authorisation — nothing is approved per call on the
# audio path (TOOL-4) — so it is read when a call starts, and what a call offers
# is fixed from then on: a grant changed during a call takes effect at the next.
#
# The clock reads the time and touches nothing outside the process, so it is
# granted to every call. The numbers: a tool call has 30 s before the turn cuts
# it off and tells the model it timed out (TOOL-5) — longer than the 1500 ms
# after which a turn owes the user a spoken filler (LAT-5), so a slow tool is
# covered before it is cut off — and a result is truncated to 4000 characters
# before the model is given it, with the truncation stated in the text (TOOL-8).
#
# Elia is granted as well, and the tool that reaches it is a call's only door to
# Elia (`specs/elia.md`, ELIA-1): a coarse grant, since what it authorises is
# every operation Elia's API offers, and the address and token it needs are
# environment and not code (ELIA-5).
#
# The voice is granted too (`specs/voice-switch.md`, VOICE-6): what it authorises
# is another synthesis voice for the call it is spoken in — one of the vendors
# and voices this configuration offers for `:tts` (LAB-7) — and not a key, a
# secret or anything of the machine's, so a call can be repointed mid-sentence
# without ending it.
#
# Hearing is granted as well (`specs/hearing.md`, HEAR-10): what it authorises is
# another speech-to-text recogniser for the call it is spoken in — one of the
# vendors and models this configuration offers for `:stt` (LAB-7) — and not a key
# or anything of the machine's, so a recogniser can be switched mid-call when the
# one the call hears with does not keep up with the room.
#
# Quiet is granted with it (`specs/async-conversation.md`, ASYNC-13): what it
# authorises is silence mode on the call it is spoken in, which only the user's
# own next turn lifts — the model can silence a call, never make it talk.
#
# A tool that works in the background — Elia — is bounded by the task deadline
# and not by the turn's (ASYNC-14, TOOL-9): five minutes, since a task Elia is
# given takes minutes and the call keeps talking while it runs.
#
# A text for Elia is posted once, and the reply is read from the chat it went to
# while Elia's turn runs (`specs/elia.md`, ELIA-3, ELIA-14): twice a second is
# often enough to hear a sentence the moment it is written, and rare enough that
# the read costs Elia nothing while a chat works for minutes.
# The sessions on disk (SESS-9): a directory per session under here, holding its
# transcript and the record of each call (CONV-1, REC-2), and how many turns of a
# session a request is asked with (CONV-5).
config :voice_assistant,
  data_dir: "~/.local/share/voice_assistant",
  context_limit_turns: 20

config :voice_assistant, :tools,
  granted: [
    "clock:read",
    "elia:operate",
    "hearing:choose",
    "voice:choose",
    "voice:quiet"
  ],
  tool_timeout_ms: 30_000,
  task_timeout_ms: 300_000,
  tool_output_limit: 4_000,
  elia_poll_ms: 500,
  # The watch a session keeps on the chat it asked (`specs/monitor.md`): a read
  # every two minutes (MON-3), an update question to a chat that has said nothing
  # for ten (MON-6), a shorter wait for its answer than an ask makes (MON-7),
  # five failed reads in a row before the watch stops (MON-8), and two hours of
  # watching before it stops itself (MON-16).
  elia_monitor_ms: 120_000,
  elia_heartbeat_ms: 600_000,
  elia_update_wait_ms: 30_000,
  elia_monitor_failures: 5,
  elia_watch_max_ms: 7_200_000,
  elia_update_question: "Wat is de stand van het werk? Antwoord in één of twee zinnen."

# The stage lab (LAB-7): the vendors and models a lab page offers for a stage.
# The name is what the page shows, the module is what the stage is started with,
# and a model listed here is one the vendor really serves — a page that offered a
# model the vendor does not have would fail the call rather than the picker. The
# stage's own configured provider is the default the page preselects.
config :voice_assistant, :lab,
  vendors: %{
    stt: [
      %{
        name: "Groq",
        provider: VoiceAssistant.Speech.STT.Groq,
        models: ["whisper-large-v3-turbo", "whisper-large-v3"]
      },
      # The local recogniser (SHERPA-15): parakeet, transcribed by the speech
      # service on this machine rather than by a vendor.
      %{
        name: "Parakeet",
        provider: VoiceAssistant.Speech.STT.Sherpa,
        models: ["sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"]
      }
    ],
    llm: [
      %{
        name: "OpenRouter",
        provider: VoiceAssistant.Chat.LLM.OpenRouter,
        models: [
          "openai/gpt-4o-mini",
          "anthropic/claude-3.5-haiku",
          "meta-llama/llama-3.3-70b-instruct"
        ]
      }
    ],
    tts: [
      %{
        name: "Groq",
        provider: VoiceAssistant.Speech.TTS.Groq,
        models: ["canopylabs/orpheus-v1-english"],
        voices: ["autumn", "diana", "hannah", "austin", "daniel", "troy"]
      },
      # The local voice (PIPER-9). Piper's voice *is* its model file, so the two
      # pickers are offered the same names, and the one below is what to try when
      # the machine has not said which voices it has installed: `PIPER_VOICES`
      # names them in `config/runtime.exs`.
      %{
        name: "Piper",
        provider: VoiceAssistant.Speech.TTS.Piper,
        models: ["en_US-lessac-medium"],
        voices: ["en_US-lessac-medium"]
      },
      # And the same voices through the speech service (SHERPA-15), which
      # `SHERPA_VOICES` names when the machine has said which it has.
      %{
        name: "Sherpa",
        provider: VoiceAssistant.Speech.TTS.Sherpa,
        models: ["nl_NL-alex-medium"],
        voices: ["nl_NL-alex-medium"]
      }
    ]
  }

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
