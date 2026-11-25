# Stem

A local, real-time voice assistant: **speech in, speech out**, in Elixir/Phoenix.

Hold up the browser mic, speak, and it answers aloud — and you can still
interrupt it. One WebSocket per call carries the audio both ways:

```
mic ──PCM──> VAD ──> streaming STT ──> LLM (streaming, tools) ──> clause TTS ──PCM──> speaker
                           ▲                                          │
                           └─────────── barge-in: cancel ─────────────┘
```

The design target is one number: **under ~800 ms from the end of your speech to
the first audio out of the speaker**, and under ~150 ms from you starting to
talk to it going quiet (`specs/latency.md`). Everything about the audio path
follows from that, which is why it is a streaming pipeline rather than "record
a clip, POST it, get a file back".

## Status

**Phases 1 to 3 are in** (`specs/plans/build-order.md`). What runs today: one
WebSocket per call carrying PCM16 both ways, server-side voice-activity detection
and the call's four states, and streaming speech to text, so a hypothesis appears
on the page while you are still speaking. The model and synthesis are not built
yet — an echo stage stands in for both, which is why you hear your own voice back
and no reply. Phases 4 to 8 build the rest: the model with tools, clause-by-clause
synthesis, barge-in end to end, the latency gate, the transcript and access, and
more tools. The legacy batch pipeline this replaced — `POST /api/round`,
record-upload-wait-download — is preserved on the git branch `legacy`; its
provider adapters and its `plug:` test seam are worth porting.

## Stack

- **Elixir / Phoenix**, one process per call, one supervised process per
  utterance, so barge-in is a subtree shutdown rather than a flag
- **Transport**: one WebSocket per call, binary PCM16 16 kHz mono both ways; the
  browser does acoustic echo cancellation. WebRTC is deliberately out of scope
  for v1 (`specs/transport.md`)
- **STT / LLM / TTS**: each a behaviour with streaming, cancellable stages, so
  the providers are configuration — Groq or OpenAI Whisper, OpenRouter or
  anything else, OpenAI TTS (`specs/providers.md`)
- **No database**, no Ecto: a call's transcript is an append-only NDJSON log

## Getting started

```sh
mix setup          # deps and assets
mix phx.server     # http://localhost:4010 in dev
```

Then open http://localhost:4010, click the mic and speak. `localhost` counts as a
secure context, so the browser allows microphone access; on any other host you
need HTTPS.

Speech to text needs a key, and a key is environment rather than code: it is read
in `config/runtime.exs` at boot, so a server that is already running does not see
a later change.

```sh
GROQ_API_KEY=… mix phx.server
```

The variable is named for the vendor — `GROQ_API_KEY` for speech to text today,
and `OPENROUTER_API_KEY` and `OPENAI_API_KEY` for the model and synthesis when
phase 4 lands. Nothing loads a `.env` file, no key is ever committed, and without
one the stage fails its utterance with a message naming it while the call carries
on.

## Tests

```sh
mix precommit      # compile (warnings as errors), format, test
mix test test/voice_assistant/call_test.exs
```

No test needs the network or an API key: a provider is exercised against an
in-process `Plug`, and the pipeline against fake providers replaying checked-in
audio fixtures. The latency harness measures the real pipeline the same way and
asserts the budget (`specs/harness.md`). The two corpus lints — spec hygiene and
test traceability — run in the same suite, so a spec that breaks their rules
fails it.

## Layout

| Path | Role |
| --- | --- |
| `lib/voice_assistant/call.ex` | One process per call: the socket, the state machine, the utterance trees |
| `lib/voice_assistant/vad.ex` | Voice-activity detection over the inbound frames |
| `lib/voice_assistant/utterance.ex` | One process per spoken turn: today the echo stage, later STT → LLM → TTS |
| `lib/voice_assistant/audio.ex` | PCM16 helpers: frame levels and framing |
| `lib/voice_assistant/providers.ex` | Resolving each stage's provider and settings from config |
| `lib/voice_assistant/speech/stt.ex` | The streaming speech-to-text behaviour |
| `lib/voice_assistant/speech/stt/stream.ex` | The stage a call feeds: rolling hypotheses, pacing, cancellation |
| `lib/voice_assistant/speech/stt/groq.ex` | Groq's transcription API |
| `lib/voice_assistant_web/call_socket.ex` | The WebSocket: audio in, audio out, control events |
| `assets/js/voice.js` | Capture, playback and the page's state display |
| `priv/static/js/pcm-worklet.js` | The AudioWorklet that captures PCM |
| `test/support/` | The fakes, the audio helpers and the two corpus lints |

The modules the specs name but that do not exist yet — `pipeline.ex`,
`speech/tts.ex`, `chat/llm.ex`, `tools/`, `transcript.ex` — are in
`specs/plans/build-order.md`.

## Specs

`specs/README.md` is the index and the workflow; what the corpus must hold to is
in `specs/spec-hygiene.md` (SPEC) and `specs/test-traceability.md` (TRACE).
