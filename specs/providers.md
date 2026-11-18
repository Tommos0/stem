# Providers

Status: Draft

Speech to text, the model and text to speech are three behaviours, and the
pipeline names no vendor. That much the legacy app already had right, and its
providers and their `plug:` test seam are worth porting — but its behaviours
were request/response, which cannot carry a partial hypothesis or a clause, so
every one of them changes shape here. A stage is a handle you feed and read and
can close at any moment (`specs/pipeline.md`, PIPE-6): that is what makes the
vendors interchangeable at all, because the streaming primitive is the only
thing all of them actually have in common.

## Requirements

- **PROV-1** Speech to text, the model and text to speech are each a behaviour,
  and the pipeline references no vendor module.
- **PROV-2** Every behaviour is streaming and cancellable: a stage is opened,
  fed, read as events arrive, and closed.
- **PROV-3** Speech to text opens a stream, accepts audio chunks and emits
  `{:partial, text}` and `{:final, text}` events.
- **PROV-4** The model streams text deltas and tool calls, and ends with a final
  message carrying the stop reason.
- **PROV-5** Text to speech accepts text and returns an abortable stream of
  audio chunks for it.
- **PROV-6** Each stage's provider is configuration: switching a vendor or a
  model is a configuration change with no code change.
- **PROV-7** A provider reads its key from configuration and fails its stage with
  a message naming the stage when the key is missing, rather than raising.
- **PROV-8** A provider is tested against an in-process `Plug` through a
  `plug:` option, so its request building and response parsing are tested with
  no network and no key.
- **PROV-9** A provider that returns malformed or unexpected data yields an
  error the pipeline handles (`PIPE-7`) and never a crash.

## Configuration

One key per stage, so a stage can be pointed at a different account or vendor
without touching another:

- `:stt` — `provider:`, `model:`, `api_key:`, `url:`
- `:llm` — `provider:`, `model:`, `api_key:`, `url:`
- `:tts` — `provider:`, `model:`, `voice:`, `api_key:`, `url:`

Built in: `VoiceAssistant.Speech.STT.Groq`, `…STT.OpenAI`,
`…Chat.LLM.OpenRouter`, `…Speech.TTS.OpenAI`.

## Out of scope

- Streaming vendors that speak WebSocket rather than HTTP chunks: an adapter for
  one is a later provider, and nothing in the behaviours assumes HTTP.
- Local models (`whisper.cpp`, llama.cpp, Piper), which are candidate providers
  of the same three behaviours.
- Automatic performance-based selection between two providers for one stage.

## Tests

- No test: PROV-1 to PROV-9 — no code yet; the behaviours arrive in phases 3
  and 4 (`specs/plans/build-order.md`), with each provider's request building
  tested against an in-process `Plug`.
