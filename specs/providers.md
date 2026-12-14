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
- **PROV-10** A stage's request goes through the proxy the environment names
  (`https_proxy`, else `http_proxy`), which the HTTP client does not read itself.
- **PROV-11** A partial never takes back what an earlier one said. The stage
  emits as `{:partial, text}` only what successive transcriptions of the same
  audio agree on, and only more of it as they agree on more, so a transcript
  read while the user is still speaking only ever grows. The final is the
  vendor's transcription of the whole utterance, and need not agree with the
  partials.

- **PROV-12** Synthesis delivers a clause's audio as it is read: a provider
  hands the stage each stretch of that audio as the vendor writes it, and the
  stage frames and emits those stretches before the vendor's answer for the
  clause is complete.
- **PROV-13** A provider whose vendor is a service on this machine reads no key
  and is handed no proxy, because the environment's proxy is not what reaches it
  (`specs/piper.md`, PIPER); a stage that cannot reach its vendor — the service
  or the network — fails with a message naming the stage rather than raising
  (PROV-7).
- **PROV-14** A stage pointed at a provider other than the one configuration
  gives it — a lab page's choice, `specs/lab.md` LAB-7 — is built from that
  provider's own defaults: the configured vendor's address, key, model and voice
  reach no other vendor, so a local service is reached at its own address and
  with no key at all. The stage's provider-neutral `:options` still apply to it,
  and a stage pointed at the provider it is configured with keeps its
  configuration as it stands.
- **PROV-15** The tree ships speech to text pointed at the local speech
  service's recogniser (parakeet) and text to speech at the service's voices,
  and names those same two providers when configuration names none, so a call
  needs no key for speech in or out (`specs/sherpa.md`, SHERPA-7, SHERPA-4;
  PROV-13). A vendor is a configuration change away (PROV-6) and the lab still
  offers both (LAB-7). A machine that has not installed the service fails those
  two stages rather than a call crashing: the stage names itself in an error
  (SHERPA-13), and synthesis says the address it reached for (SHERPA-5).

- **PROV-16** A provider whose vendor streams the model's reasoning emits it as
  `{:reasoning, text}` beside the reply's deltas, piece by piece as the vendor
  writes it, and emits no such event for a stream whose model gives none.

- **PROV-17** A speech-to-text provider answers whether it could transcribe an
  utterance now — without audio, and without a stage being opened for it — with
  `:ok` or with the reason it could not, so that a caller may settle a
  recogniser before it is given one; a provider that does not answer the
  question is one taken as able (`specs/hearing.md`, HEAR-6).

## Configuration

One key per stage, so a stage can be pointed at a different account or vendor
without touching another:

- `:stt` — `provider:`, `model:`, `api_key:`, `url:`, and the two that pace a
  hypothesis: `partial_interval_ms:` (500), how often the audio so far is asked
  about again while the user is still speaking, and `min_audio_ms:` (200), the
  least audio worth asking about at all. They are the stage's defaults, and a
  provider supplies its own where its pace is not free: the shipped local
  recogniser asks every three seconds instead (SHERPA-7), a hypothesis there
  being a whole decode of the utterance so far
- `:llm` — `provider:`, `model:`, `api_key:`, `url:`
- `:tts` — `provider:`, `model:`, `voice:`, `api_key:`, `url:`

The shipped value of each is the local speech service for `:stt` and `:tts` and
the OpenRouter vendor for `:llm` (PROV-15), with the stage's provider supplying
the rest.

A provider also declares the share its stage is held to — `budget/0`, one
per-stage budget key — so the number a stage is reported over travels with the
provider it is pointed at rather than with the machine (LAT-9,
`specs/latency.md`).

Built in: `VoiceAssistant.Speech.STT.Groq`, `…Chat.LLM.OpenRouter` and
`…Speech.TTS.Groq`. Each of them speaks a vendor's HTTP API and nothing more,
so a stage can be pointed at another vendor of the same shape — OpenAI's
transcription or speech endpoint, say — by configuration alone (PROV-6). A key
reaches a stage from the
environment through `config/runtime.exs`; it is never written into the tree, and
its variable is named for the vendor — `GROQ_API_KEY` for Groq — so the stage and
its vendor read the same in configuration and in the environment.

What the tree ships pointed at a vendor is the model alone: speech in and speech
out are the local service's recogniser and voices (PROV-15), which read no key
(PROV-13), so a stage that wants a key is a stage somebody pointed at a vendor.

A stage can also be pointed at a service on this machine, which has no vendor and
no key: `specs/piper.md` (PIPER) configures it with the address to reach it at
and nothing to authorise (PROV-13).

That is why a stage's configuration describes the provider it names and no
other: a stage run with another provider for one call (`specs/lab.md`, LAB-7) is
built from that provider's own defaults under the stage's `:options`, and none of
the configured vendor's settings reach it (PROV-14). A local service keeps its
address in its own key (`:piper`, `:sherpa`), so nothing about it has to be said
twice.

The proxy is not a per-stage setting (PROV-10): a stage hands its request the
proxy the environment names, because the HTTP client does not read those
variables itself, and a network that needs one is otherwise a network where
every stage fails on name resolution.

## Out of scope

- Streaming vendors that speak WebSocket rather than HTTP chunks: an adapter for
  one is a later provider, and nothing in the behaviours assumes HTTP.
- Local models (`whisper.cpp`, `llama.cpp`), which are candidate providers of
  the same three behaviours. Piper, the local voice, was one of these and is
  built: it is `specs/piper.md` (PIPER), and sherpa-onnx, which runs all
  three legs on this machine, is `specs/sherpa.md` (SHERPA).
- Automatic performance-based selection between two providers for one stage.

## Implementation

- `lib/voice_assistant/providers.ex` — the provider and the settings of each
  stage, and the settings a stage is given for a provider other than the
  configured one (PROV-1, PROV-6, PROV-7, PROV-14)
- `lib/voice_assistant/call.ex` — each stage's settings from the provider the
  call was handed for it, or from the configured one (PROV-14)
- `lib/voice_assistant/speech/stt.ex` — the streaming behaviour (PROV-1,
  PROV-2, PROV-3)
- `lib/voice_assistant/speech/stt/stream.ex` — the handle the pipeline feeds and
  closes, with the rolling hypothesis every HTTP vendor's speech to text shares
  (PROV-2, PROV-3, PROV-6, PROV-9, PROV-11)
- `lib/voice_assistant/speech/stt/groq.ex` — Groq's transcription API (PROV-7,
  PROV-8, PROV-9)
- `lib/voice_assistant/chat/llm.ex` — the model's streaming behaviour (PROV-1,
  PROV-2, PROV-4)
- `lib/voice_assistant/chat/llm/stream.ex` — the stream every model provider
  shares: the request in its own process, the deltas and tool calls it emits,
  and the end or the failure (PROV-2, PROV-4, PROV-9)
- `lib/voice_assistant/chat/llm/openrouter.ex` — OpenRouter's chat completions:
  text deltas, tool calls and the stop reason (PROV-4, PROV-7, PROV-8, PROV-9,
  PROV-10)
- `lib/voice_assistant/speech/tts.ex` — synthesis's streaming behaviour (PROV-1,
  PROV-2, PROV-5, PROV-12)
- `lib/voice_assistant/speech/tts/stream.ex` — the stage every synthesis
  provider shares: the clauses in the order they were given, one request at a
  time, and the audio framed as the transport writes it (PROV-2, PROV-5,
  PROV-9, PROV-12)
- `lib/voice_assistant/speech/tts/wav.ex` — the WAV a synthesis vendor answers
  with, walked as it arrives: the rate its header names, the audio handed over
  where it lands, and a `data` chunk of a known length read as the audio it is
  (PROV-5, PROV-9, PROV-12)
- `lib/voice_assistant/speech/tts/groq.ex` — Groq's speech endpoint, which is
  the OpenAI shape: the audio of one clause, read as it arrives (PROV-5,
  PROV-7, PROV-8, PROV-9, PROV-10, PROV-12)
- `lib/voice_assistant/audio.ex` — the frames the transport writes, and the
  resample that brings a vendor's answer to its rate, one stretch at a time
  (PROV-5, PROV-12)

## Tests

- `test/voice_assistant/providers_test.exs` (PROV-1, PROV-6, PROV-7, PROV-10, PROV-14, PROV-15) — each stage's provider comes from configuration and the call's own modules name no vendor; a key comes from the stage's options or its configuration, and a missing one is reported by name rather than raised; a stage pointed at a provider other than its configured one takes that provider's own defaults — a local service's address rather than the configured vendor's, and none of that vendor's key — while the stage's `:options` still apply and a stage pointed at the provider it is configured with keeps its configuration; the proxy the environment names becomes the request options the HTTP client takes, and a value that is not a URL is no proxy rather than a crash.
- `test/voice_assistant/speech/stt_test.exs` (PROV-2, PROV-3, PROV-9, PROV-11) — a stage is opened, fed audio and sends hypotheses before the speech ends, and a final on close of speech; it asks its vendor on `:partial_interval_ms` and waits for an answer rather than asking again for each hypothesis it has emitted; a partial carries only what successive hypotheses agree on, so a vendor that revises an earlier word does not take back a transcript already read, while the final is that vendor's own transcription; closing it abandons the stream with no further events; a provider's failure or malformed hypothesis arrives as an event and never as a crash.
- `test/voice_assistant/speech/stt/groq_test.exs` (PROV-7, PROV-8, PROV-9) — the request built against an in-process `Plug`: the WAV the audio is wrapped in, the model and the bearer key, and the transcript parsed out of the response; a missing key, an HTTP error and an unexpected payload each come back as an error.
- `test/voice_assistant/speech/stt/groq_test.exs`, `speech/stt/sherpa_test.exs` (PROV-17) — a provider answers whether it could transcribe now without audio and without a stage: a stage with no key answers the reason it cannot, and one whose service is asked against an in-process `Plug` answers that it could, or says why not when the service does not answer or does not list the model.
- `test/voice_assistant/chat/llm/openrouter_test.exs` (PROV-16) — a chunk whose
  delta carries the model's reasoning is emitted as `{:reasoning, text}` beside
  the reply's deltas, and a chunk with no reasoning emits none.
- `test/voice_assistant/call_test.exs` (PROV-3, PROV-14) — the call opens the configured stage and passes the hypotheses and the final it emits to the socket; and a stage the call is handed another provider for is started with that provider's own settings, so a choice of another vendor reaches it at its own address and with none of the configured vendor's key.
- `test/voice_assistant/chat/llm_test.exs` (PROV-2, PROV-4) — a model stage is opened, given a context, read as text deltas and a tool call arrive, and closed at the stop reason; closing it ends the stream and stopping it abandons it rather than waiting for the rest.
- `test/voice_assistant/chat/llm/openrouter_test.exs` (PROV-4, PROV-7, PROV-8, PROV-9, PROV-10) — the request built and the answer parsed against an in-process `Plug`: the model and the messages sent, the bearer key, and the text deltas, the tool call and the stop reason read out of a streamed body; a missing key, an HTTP error and an unexpected payload each come back as an error rather than a crash.
- `test/voice_assistant/speech/tts_test.exs` (PROV-2, PROV-5, PROV-9, PROV-12) — a stage is opened, given clauses and read as the audio for them arrives, framed as the transport writes (XPORT-2); a clause whose audio the provider hands over in parts is framed as the parts arrive, so its first frames are out before the provider has finished; two clauses are spoken in the order they were given, one request at a time; closing ends the stream once what was given is spoken; stopping abandons the clause in flight, so the vendor is asked for nothing more; a provider that fails, raises or never answers arrives as an event and never as a crash.
- `test/voice_assistant/speech/tts/groq_test.exs` (PROV-5, PROV-7, PROV-8, PROV-9, PROV-12) — the request built against an in-process `Plug`: the model, the voice, the clause and the bearer key it posts, and the audio parsed back out of a WAV answer — at the rate that answer's own header names, and from its `data` chunk rather than from the chunk after `fmt `, the RIFF and data lengths being the `0xFFFFFFFF` a streaming encoder writes; and the same answer with the lengths an encoder that holds the whole answer before it answers writes, which is the same audio rather than an answer with none in it; a chunked answer's audio reaches the stage chunk by chunk, and comes to the same bytes as that answer read at once; a missing key, an HTTP error, an answer that is not audio and a WAV that is not PCM16 mono each come back as an error.
- No test: PROV-13 — the local provider it describes is `specs/piper.md`, which accounts for it: its own tests stand in `test/voice_assistant/speech/tts/piper_test.exs`.
- `test/voice_assistant/audio_test.exs` (PROV-5, PROV-12) — a vendor's 24 kHz or 48 kHz clip comes back at the transport's 16 kHz, a second of it for a second of it and with the tone where it was, rather than folded down into the speech band; and the streaming resampler gives the same bytes as that whole-clip resample, whatever chunk sizes the clip is fed in.
