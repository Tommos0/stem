# Piper, a local voice

Status: Implemented

Piper is a speech synthesis engine that runs on this machine: a service that
holds one or more voices and answers an HTTP request with the audio for a piece
of text. It has no vendor, needs no key and reaches no network, which is why it
is worth a stage of its own — a whole leg of the audio path that costs nothing
per character, works offline, and can speak in any of the voices installed.
It is a synthesis provider like any other, so the pipeline knows nothing about
it beyond the behaviour (`specs/providers.md`, PROV-1, PROV-5), and pointing the
`:tts` stage of a call at it is a configuration change (PROV-6).

What it costs is latency, and that is the number to settle before a call is
given it. Piper answers with a clause's whole WAV, so a clause's synthesis is one
burst of audio: the socket writes that burst out at the rate it plays and the
next clause is synthesized while it does, so what a clause costs the reply is the
first clause's synthesis — LAT-1 — and not the silence between clauses, which
LAT-3 bounds (`specs/latency.md`). Measured on this machine through this provider,
one clause costs 0.17 to 0.53 s warm at 14 to 237 characters, and 1.3 to 3.1 s
for the first clause after the service starts, while it loads its model. That
time is a property of the voice's quality tier, the machine and the speaking
speed, so the voice is chosen on those numbers (LAT-8), and a call may speak with
it (the decision in `specs/plans/build-order.md`, phase 9).

## Requirements

- **PIPER-1** `VoiceAssistant.Speech.TTS.Piper` is a synthesis provider: a stage
  is opened for one reply, fed the clauses the pipeline cuts out of it, closed at
  the end of the reply, and stopped when the reply is cancelled (PROV-1, PROV-2,
  PROV-5).
- **PIPER-2** One clause is one `POST` of that clause, as JSON, to `synthesize`
  on the configured service's address, and the body of the answer is that
  clause's audio.
- **PIPER-3** The provider reads no key, so a `:tts` stage configured with no
  `:api_key` is not a stage that failed (PROV-7), and it hands its request no
  proxy (PROV-10, PROV-13).
- **PIPER-4** The rate the answer's own WAV header names is the rate its audio is
  taken to be at, and it is resampled to the rate the transport writes
  (`specs/transport.md`, XPORT-3); an answer is read as audio by its body and not
  by its content type, which this service does not set, and its WAV is a plain
  one — the `data` chunk declares the audio's own length
  (`lib/voice_assistant/speech/tts/wav.ex`, PROV-5).
- **PIPER-5** A clause that cannot be spoken — the service does not answer, its
  answer is not a success, its body is not a PCM16 mono WAV — is an error event
  (`{:error, reason}`) and never a raise (PROV-9, `specs/pipeline.md`, PIPE-7).
- **PIPER-6** Opening a stage asks the service who it is (`GET` of `info` on the
  same address), and a service that does not answer is `{:error, message}` naming
  the stage and the address it reached for (PROV-7).
- **PIPER-7** The service's address, the voice to speak in and that voice's
  settings are configuration: `:url`, `:voice`, `:length_scale` and `:speaker`,
  each sent with a request when it is configured, and the service's own voice
  used when none is named (PROV-6).
- **PIPER-8** The provider is tested against an in-process `Plug` through its
  `:plug` option: what it sends and what it makes of an answer, with no Piper
  installed, no network and no key (PROV-8, `specs/harness.md`, HARNESS-6).
- **PIPER-9** Piper is one of the synthesis vendors a lab page can be run on,
  with the voices configured for it, so a voice can be tried and measured with no
  code change (`specs/lab.md`, LAB-7).

## Configuration

- `:tts` — `provider: VoiceAssistant.Speech.TTS.Piper`, `url`
  (`http://127.0.0.1:5000`), `voice` (nil: the service's own voice),
  `length_scale` (nil: the voice's own), `speaker` (nil: the voice's own),
  `timeout_ms` (10_000, as the other providers') and `plug:` (nil); the stream's
  own `chunk_ms` (20) frames the audio as the socket writes it
  (`specs/transport.md`, XPORT-2). There is no `:api_key`, and none is read.
- This service answers a WAV with no audio content type on it, so an answer is
  judged by its body — `RIFF`/`WAVE` magic and a rate in the header — rather than
  by a header the service did not set (PIPER-4). An answer whose bytes are not a
  WAV at all is malformed rather than raw audio, because there is no vendor rate
  here to take those bytes at.
- `PIPER_URL` and `PIPER_VOICES` are read in `config/runtime.exs`: where the
  service runs and which voices are installed on this machine are environment and
  not code, as a key is (PROV-6). A name that is not one of `PIPER_VOICES` is a
  page whose call fails on the service's own answer rather than a picker that
  cannot offer it.
- `:lab` — a synthesis vendor named for the service, whose voices are listed as
  both its models and its voices: for piper the voice *is* the model file, and a
  lab page's two pickers each need a name (LAB-7). The provider reads the voice
  from `:voice`, or from `:model` when a page names it only there.
- The `:tts` stage's provider stays as configured (PROV-6): giving the local
  voice to calls is a configuration change, made once a voice is measured inside
  LAT-3's gap.

## Out of scope

- Running the Piper service: the provider speaks to one that is running already.
  This app does not install it, start it, supervise it or stop it, and a service
  that is not running is a stage that says so (PIPER-6).
- A clause's audio before it is complete: this service answers with a clause's
  whole WAV, so there is nothing in it to hand over earlier than the whole clause
  (PROV-12).
- Piper's other shapes by the same name: its command-line interface, which loads
  the voice model on every run, and the legacy C++ binary with its line protocol.
- Which voice a given machine should use: that is a measurement, not a
  requirement (LAT-8).

## Implementation

- `lib/voice_assistant/speech/tts/piper.ex` — the provider (PIPER-1 to PIPER-8)
- `lib/voice_assistant/speech/tts/wav.ex` — the WAV reader both HTTP synthesis
  providers read their answers with: the walk over an answer's chunks, the rate
  its header names, and the audio handed to the stage where it lands (PIPER-4,
  PROV-5, PROV-12)
- `lib/voice_assistant/speech/tts/groq.ex` — the other provider, which reads its
  answers through that same reader (PROV-5)
- `lib/voice_assistant/speech/tts/stream.ex` — the stage both share: one clause
  at a time, framed as the transport writes it (PROV-2, PROV-5)
- `config/config.exs`, `config/runtime.exs` — the lab's vendor entry, and the
  environment's `PIPER_URL` and `PIPER_VOICES` (PIPER-7, PIPER-9)

## Tests

- `test/voice_assistant/speech/tts/piper_test.exs` (PIPER-1 to PIPER-8) — the request built against an in-process `Plug`: the clause as JSON with no key on it, the voice and its settings sent when they are configured and left out when they are not, and the voice a lab page picked; the audio at the rate the answer's own header names, brought to the transport's 16 kHz, and read by that body rather than by the content type the service did not set; an answer that is not a WAV, one with no audio in it and one whose audio is not PCM16 mono each come back as an error rather than a raise; a stage is opened, speaks the clause it is given and closes; and opening asks the service who it is, a service that does not answer being a stage that names itself and the address it reached for.
- `test/voice_assistant/lab_test.exs` (PIPER-9, LAB-7, LAB-9) — the tree's own configuration offers Piper beside Groq, with the voices configured for it, and a choice made on a page reaches the stage as piper with that voice.
- Not measured, and not a requirement: the live one — nothing here installs Piper or a voice, so the synthesis of one clause on this machine is not measured by the suite. It is a measurement rather than a requirement: what a voice costs decides whether a *call* should speak with it (`specs/latency.md`, LAT-8, and the open decision in `specs/plans/build-order.md`).
