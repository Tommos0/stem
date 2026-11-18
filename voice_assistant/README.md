# Voice Assistant

A voice assistant web app: **speech in, speech out**.

Hold up the browser mic, speak, and the assistant answers aloud:

```
microphone clip ──> STT API ──> OpenRouter LLM ──> TTS API ──> browser audio
```

Each stage is a behaviour (`VoiceAssistant.Speech.STT`,
`VoiceAssistant.Chat.LLM`, `VoiceAssistant.Speech.TTS`), so the providers are
plain configuration — swap Groq for OpenAI, OpenAI for ElevenLabs, or
OpenRouter for anything else without touching the pipeline or the web layer.

## Stack

- **Elixir / Phoenix** — one controller (`POST /api/round`), a bit of vanilla JS
  in the browser, no asset build step
- **STT** — Groq's hosted Whisper (`whisper-large-v3-turbo`) by default; OpenAI
  Whisper is built in as an alternative
- **LLM** — OpenRouter (default `openai/gpt-4o-mini`; any OpenRouter model slug
  works)
- **TTS** — OpenAI speech (`gpt-4o-mini-tts`, voice `alloy`) by default

The browser handles turn-taking: a small RMS-based voice-activity detector
stops the recording when you pause for ~1.4s, so you don't have to click twice.
Conversation history is kept client-side and sent with each turn as JSON; the
server trims it to the configured `max_history`.

## Getting started

```sh
cd voice_assistant

# 1. Point the app at your keys (see .env.example)
export GROQ_API_KEY=...        # speech to text
export OPENAI_API_KEY=...      # text to speech
export OPENROUTER_API_KEY=...  # the assistant's brain

# 2. Install deps and start the server
mix setup
mix phx.server
```

Then open [localhost:4000](http://localhost:4000), click the mic and speak.
`localhost` counts as a secure context, so the browser allows microphone
access; on other hosts you need HTTPS.

> Audio autoplay: the reply is played programmatically after the fetch. Some
> browsers (notably Safari and mobile Chrome) block that unless the user has
> interacted with the page first — clicking the mic counts as interaction, so
> in practice it works, but if playback is ever blocked the status line says so.

## Configuration

Defaults live in `config/config.exs`; everything can be overridden per
environment with environment variables (read in `config/runtime.exs`):

| Variable            | Stage | Meaning                              |
| ------------------- | ----- | ------------------------------------ |
| `GROQ_API_KEY`      | STT   | Groq API key                         |
| `OPENAI_API_KEY`    | TTS   | OpenAI API key                       |
| `OPENROUTER_API_KEY`| LLM   | OpenRouter API key                   |
| `STT_PROVIDER`      | STT   | Provider module name (see below)     |
| `TTS_PROVIDER`      | TTS   | Provider module name                 |
| `LLM_PROVIDER`      | LLM   | Provider module name                 |
| `STT_MODEL`         | STT   | e.g. `whisper-large-v3-turbo`        |
| `TTS_MODEL`         | TTS   | e.g. `gpt-4o-mini-tts`               |
| `TTS_VOICE`         | TTS   | e.g. `alloy`, `nova`, `shimmer`      |
| `LLM_MODEL`         | LLM   | any OpenRouter slug                  |
| `OPENROUTER_SITE_URL`, `OPENROUTER_APP_NAME` | LLM | optional attribution headers |

### Switching a provider

Say you want OpenAI for STT and ElevenLabs for TTS:

```elixir
# config/config.exs
config :voice_assistant,
  stt: [provider: VoiceAssistant.Speech.STT.OpenAI, model: "whisper-1"],
  tts: [provider: MyApp.Speech.TTS.ElevenLabs, voice: "rachel"]
```

A provider is any module implementing the behaviour:

```elixir
@callback transcribe(audio :: binary(), opts :: keyword()) ::
            {:ok, String.t()} | {:error, term()}
```

Providers raise no surprises: they read their key from the call options first,
then from `Application` env (`GROQ_API_KEY`, `OPENAI_API_KEY`,
`OPENROUTER_API_KEY` by default). Every provider accepts `url:` and `plug:` in
`opts` so it can be unit-tested without real network traffic — see
`test/voice_assistant/speech/stt/groq_test.exs`.

## API

`POST /api/round` — `multipart/form-data`

| Field     | Value                                                        |
| --------- | ------------------------------------------------------------ |
| `audio`   | the recording (webm/opus, or mp4 from Safari)                |
| `history` | optional JSON array of earlier turns (`role`/`content`)      |

Success: `200 audio/mpeg` with the spoken reply in the body, and the display
text in the `x-transcript` and `x-reply` headers (percent-encoded UTF-8).

Errors: `400` for a missing/empty upload or bad history JSON, `502` when a
provider fails or a key is missing (the JSON `error` field is human-readable).

## Tests

```sh
mix test
```

The suite runs the whole pipeline against fake providers, and every real
provider's request building/response parsing against an in-process Plug
(`plug:` option), so it needs no network and no API keys.
