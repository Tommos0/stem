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

**Phase 1 is in.** The spec set is approved and the skeleton is built: a Phoenix
app at the repo root, the two corpus lints (spec hygiene and test traceability)
failing the suite on a spec that breaks the rules, and the first audio fixture
with its loader. There is no audio path yet — phases 2 to 6
(`specs/plans/build-order.md`) build it. The legacy batch pipeline this replaced
— `POST /api/round`, record-upload-wait-download — is preserved on the git
branch `legacy`; its provider adapters and its `plug:` test seam are worth
porting.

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

Nothing to run yet. What it will take:

```sh
mix setup          # deps, assets
mix phx.server     # http://localhost:4000
```

then, with keys in the environment (`STT_API_KEY`, `LLM_API_KEY`,
`TTS_API_KEY` — see `config/runtime.exs` when it exists), open the page, click
the mic and speak. `localhost` counts as a secure context, so the browser allows
microphone access; on any other host you need HTTPS.

## Tests

```sh
mix precommit      # compile (warnings as errors), format, test
mix test test/voice_assistant/pipeline_test.exs
```

No test needs the network or an API key: providers are exercised against an
in-process `Plug`, and the pipeline against fake providers replaying checked-in
audio fixtures. The latency harness measures the real pipeline the same way and
asserts the budget (`specs/harness.md`).

## Layout

| Path | Role |
| --- | --- |
| `lib/voice_assistant/call.ex` | One process per call: the socket state, the conversation, the utterance trees |
| `lib/voice_assistant/utterance.ex` | One process per spoken turn: VAD → STT → LLM → TTS, cancellable as a subtree |
| `lib/voice_assistant/pipeline.ex` | The stages, wired; clause-level TTS and the timing stamps |
| `lib/voice_assistant/speech/stt.ex` | `transcribe/2` behaviour: partial and final hypotheses |
| `lib/voice_assistant/speech/tts.ex` | `synthesize/2` behaviour: an abortable chunk stream |
| `lib/voice_assistant/chat/llm.ex` | `reply/2` behaviour: token deltas and tool calls |
| `lib/voice_assistant/providers.ex` | Resolving each stage's provider from config |
| `lib/voice_assistant/tools/` | The tools, and the capability scoping that replaces per-call approval |
| `lib/voice_assistant/transcript.ex` | The append-only call log |
| `lib/voice_assistant_web/channels/call_socket.ex` | The WebSocket: audio in, audio out, control events |

Paths the specs name but that do not exist yet are listed in
`specs/plans/build-order.md`.

## Specs

`specs/README.md` is the index and the workflow; what the corpus must hold to is
in `specs/spec-hygiene.md` (SPEC) and `specs/test-traceability.md` (TRACE).
