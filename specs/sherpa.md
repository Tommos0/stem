# A local speech service

Status: Draft

Every leg of a call's audio path can run on this machine instead of at a vendor:
sherpa-onnx is one runtime that recognises speech with parakeet, speaks with
piper voices and scores voice activity with silero — offline, with no key and no
cost per character. Piper already gave synthesis one local voice
(`specs/piper.md`); this gives speech to text and voice-activity detection the
same treatment and gives synthesis a second one, so that a whole call can be run
with no vendor in it.

Like Piper it is a program on the machine and not a library in the app, so it
answers HTTP on an address of its own, and the app keeps knowing nothing about it
beyond the behaviours (`specs/providers.md`, PROV-1) and configuration (PROV-6).
What it costs is what Piper costs — a clause is answered whole, and a model is
only as fast as the machine running it. Because a clause's audio is played out as
it arrives, that cost lands on LAT-1's first clause and not on LAT-3's gap
between clauses (`specs/latency.md`); measured on this machine one clause of 14 to
237 characters costs 0.17 to 1.65 s warm and 1.3 to 3.1 s for the first one after
the service starts. Which stage of which call is given it is therefore a
measurement (LAT-8): it is what the tree ships `:stt` and `:tts` pointed at
(PROV-15), and `specs/latency.md` says what that spends.

What recognition costs is not a vendor's number. The recogniser decodes a buffer
rather than a stream, so every hypothesis is a whole decode of the audio so far
and the final is one more of the same length, and on this machine a decode costs
about 215 ms per second of audio — measured at 1 s 256 ms, 3 s 700 ms, 5 s
1140 ms, 8 s 1745 ms and 11 s 2342 ms on four cores. A hypothesis every half
second would therefore spend more than the utterance lasts and leave nothing for
the decode the turn is actually waiting for, which is why the shipped pace is
three seconds (SHERPA-7) and why a hypothesis never queues in front of a final
(SHERPA-17): the hypotheses feed the live transcript, the final is what the reply
is written from, and the two are not worth the same.

The service gives a model two threads and holds it to one decode at a time, and
both were measured rather than assumed. Three threads decoded 3 s of audio in
about 1550 ms and four in about 2100 ms where two decoded it in 700 ms, and a
copy of the service that let a hypothesis and a final decode at once delivered
the final in 2215 ms where the serialised service delivered the same final in
1684 ms: a second decode in parallel spends the cores the first one needs. What
a final can still be waiting for is the hypothesis already running when the
speech ends — a decode in sherpa-onnx cannot be interrupted once it has started —
and the three second pace is what keeps that one short and rare
(`specs/latency.md`).

## Requirements

- **SHERPA-1** The repository ships the service as a program of its own — the
  program, its pinned dependencies and the unit that runs it — and the app
  starts, supervises and stops none of it.
- **SHERPA-2** The service answers four endpoints on the address `SHERPA_URL`
  names: `GET info` naming what it has loaded, `POST tts` turning one clause of
  text into a WAV, `POST asr` turning one buffer of PCM16 audio into its
  transcript, and `POST vad` scoring the audio it is given for a session, which
  `DELETE vad` ends.
- **SHERPA-3** `VoiceAssistant.Speech.TTS.Sherpa` is a synthesis provider
  (PROV-1, PROV-2, PROV-5): one clause is one `POST` of that clause to `tts`, and
  the body of the answer is that clause's audio, read as the WAV the reader
  already walks — at the rate that header names, brought to the rate the
  transport writes (PIPER-4, XPORT-3).
- **SHERPA-4** The voice to speak in, its speed and a speaker of a multi-speaker
  voice are configuration (`:voice`, `:speed`, `:speaker`), each sent with a
  request when it is configured, and the service's own voice used when none is
  named (PROV-6).
- **SHERPA-5** Opening the synthesis stage asks the service who it is (`GET` of
  `info`), and a service that does not answer is `{:error, message}` naming the
  stage and the address it reached for, rather than a reply that fails clause by
  clause (PIPER-6).
- **SHERPA-6** `VoiceAssistant.Speech.STT.Sherpa` is a speech-to-text provider
  (PROV-1, PROV-2, PROV-3): `transcribe/2` posts one buffer as raw PCM16 16 kHz
  mono and answers the transcript of it, and the partials and the final are
  `VoiceAssistant.Speech.STT.Stream`'s rolling hypothesis over that (PROV-11).
- **SHERPA-7** The recogniser's model and the two settings that pace a hypothesis
  are configuration: `:model` (a parakeet transducer), `:partial_interval_ms` and
  `:min_audio_ms` (PROV-6).
- **SHERPA-8** No leg of the service reads a key, and no request to it is handed
  the environment's proxy: it is on this machine (PROV-7, PROV-13).
- **SHERPA-9** `VoiceAssistant.VAD.Silero` is a voice-activity detector that
  scores audio with silero: it asks the service for a score per window of the
  audio it is fed, and the rules TURN-3, TURN-10, TURN-11 and TURN-12 state —
  onset confirmation, the silence window, the minimum utterance, the pre-roll and
  the hold — hold for it unchanged (TURN-13).
- **SHERPA-10** A model-based detector's two thresholds are read on the score its
  model gives, a number between 0 and 1, and its defaults are its own rather than
  the energy detector's.
- **SHERPA-11** A detector is opened for one call under a session that the
  service keeps that call's model state in, and it is told when the call ends, so
  that the state is dropped.
- **SHERPA-12** A window's verdict is delivered on the push of the frame that
  completed it, so a model-based detector answers about a frame at most one model
  window after the audio that frame carried (TURN-3).
- **SHERPA-13** A leg that cannot be reached — the service does not answer, its
  answer is not a success, or its body is not what that endpoint promises — is an
  error event naming the stage, and never a raise (PROV-7, PROV-9, PIPER-5).
- **SHERPA-14** Each of the service's providers is tested against an in-process
  `Plug` through its `:plug` option, with no service installed, no key and no
  network (PROV-8, `specs/harness.md`, HARNESS-6).
- **SHERPA-15** The lab offers the service's stages beside the vendors it already
  offers (LAB-7): its recognition as the parakeet transducer it is configured
  with, and its synthesis with the voices `SHERPA_VOICES` names, as the lab
  already offers Piper's (PIPER-9).
- **SHERPA-16** The tree ships voice-activity detection pointed at the service's
  detector (`VoiceAssistant.VAD.Silero`), and `VoiceAssistant.VAD.new/1` names
  that detector when configuration names none, as the two speech stages' own
  providers are named (PROV-15): what a call hears is judged by silero's scores
  instead of by the level of its frames, which is why the thresholds the tree
  names are scores (SHERPA-10). A machine that has not installed the service
  detects no speech rather than failing the call: the detector's error is logged
  and the audio it could not score counts as no speech, and a call nothing is
  said in ends by its own timeout (SHERPA-13, TURN-9).
- **SHERPA-17** A recognition request says whether it is a hypothesis of an
  utterance still being spoken or that utterance's final, and a hypothesis never
  stands in a final's way: one the recogniser cannot start at once — another
  decode is running, or a final is waiting — is answered at once with an empty
  transcript rather than queued, so the final is the next decode the recogniser
  starts and a call never waits behind audio nobody will read.

## Configuration

- `:sherpa` — `url` (`SHERPA_URL`, `http://127.0.0.1:5001`), the address the
  service listens on and the default each provider's own `:url` points at.
- `:tts` (the shipped default for the stage, PROV-15) —
  `provider: VoiceAssistant.Speech.TTS.Sherpa`, `url`, `voice` (nil: the
  service's own), `speed` (nil: the voice's own), `speaker` (nil: the voice's
  own), `timeout_ms` (10_000, as the other providers'), `plug:` (nil); the
  stream's own `chunk_ms` (20) frames the audio as the socket writes it
  (XPORT-2). There is no `:api_key`, and none is read (SHERPA-8).
- `:stt` (the shipped default for the stage, PROV-15) —
  `provider: VoiceAssistant.Speech.STT.Sherpa`, `url`, `model`
  (`sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8`), `partial_interval_ms` (3000),
  `min_audio_ms` (200), `timeout_ms` (10_000), `plug:` (nil); no key. The pace
  is the shipped recogniser's own rather than the stage's 500 ms
  (`specs/providers.md`): a hypothesis here is a whole decode of the utterance
  so far, and it is the final the reply waits for (`specs/latency.md`).
- `:vad` (the shipped default for the stage, SHERPA-16) —
  `provider: VoiceAssistant.VAD.Silero` (and the detector
  `VoiceAssistant.VAD.new/1` names when configuration names none), `url`,
  `speech_threshold` (0.5), `end_threshold` (0.35), `window_samples` (512, what
  silero scores at once), `timeout_ms` (500), `plug:` (nil), beside the settings
  every detector shares (`:silence_ms`, `:onset_confirm_ms`). The tree names the
  thresholds with the detector because the energy detector's own are levels and
  not scores: a machine that switches detectors switches its thresholds with it
  (SHERPA-10). The suite's own `:vad` names the level detector and its level
  thresholds, so no test reaches the service (HARNESS-5, SHERPA-14).
- `SHERPA_URL`, `SHERPA_VOICES` and `SHERPA_MODEL_DIR` are read in
  `config/runtime.exs`: where the service runs, which voices this machine has
  installed and where its models live are environment and not code, as a key is
  (PROV-6). A voice the service does not have is a page whose call fails on the
  service's own answer rather than a picker that cannot offer it.
- The tree points those three stages at these providers (PROV-15, SHERPA-16),
  so a machine that runs the service needs no key for speech in or out and
  judges what it hears with the service's own detector; a vendor is a
  configuration change away (PROV-6) and is what the lab still offers beside it
  (SHERPA-15).
- The pinned dependencies are the service's own
  (`deploy/sherpa/requirements.txt`): `sherpa_onnx` for synthesis and
  recognition, and `onnxruntime` with `numpy` for the detector's scores.

## Terms

- **Window** — the stretch of audio a model scores at once: 512 samples, 32 ms
  at the transport's rate (SHERPA-12).
- **Score** — what a model thinks is the chance that the audio it was given is
  speech, between 0 and 1, where the energy detector has a level (SHERPA-10).

## Out of scope

- Installing the service, its dependencies, its models or a voice: `deploy/`
  ships one installer for the machine, and the app installs, starts and
  supervises nothing (`specs/deploy.md`, DEPLOY-14 to DEPLOY-18).
- A clause's audio before the clause is complete: this service answers with a
  clause's whole WAV, so there is nothing in it to hand over earlier (PROV-12).
- Recognition from a stream of frames the vendor produces: the rolling hypothesis
  is what a call gets, and it is what every HTTP recogniser shares (PROV-11).
- Which model or voice a given machine should run: that is a measurement
  (`specs/latency.md`, LAT-8).
- The detector's own segmentation of an utterance: the app's detector states the
  policy and the model supplies only the score (SHERPA-9).

## Implementation

- `deploy/sherpa/server.py` — the service: the four endpoints, the recogniser,
  the synthesiser and the detector's scores (SHERPA-1, SHERPA-2)
- `deploy/sherpa/requirements.txt` — its pinned dependencies (SHERPA-1)
- `deploy/sherpa.service`, `deploy/install-sherpa` — the unit and the installer
  (SHERPA-1, `specs/deploy.md`, DEPLOY-14 to DEPLOY-18)
- `lib/voice_assistant/speech/tts/sherpa.ex` — synthesis through the service
  (SHERPA-3 to SHERPA-5, SHERPA-8, SHERPA-13)
- `lib/voice_assistant/speech/tts/wav.ex`, `speech/tts/stream.ex` — the WAV
  reader and the stage it shares with Piper (SHERPA-3)
- `lib/voice_assistant/speech/stt/sherpa.ex` — recognition through the service
  (SHERPA-6 to SHERPA-8, SHERPA-13)
- `lib/voice_assistant/speech/stt/stream.ex` — the rolling hypothesis the stage
  shares with Groq (SHERPA-6)
- `lib/voice_assistant/vad.ex` — the detector's interface and the detector a call
  runs when none is named (TURN-13, SHERPA-16)
- `lib/voice_assistant/vad/silero.ex` — the model-based detector, its windows and
  its session (SHERPA-9 to SHERPA-13)
- `lib/voice_assistant/vad/energy.ex` — the level-based detector, which is what
  a machine names instead of the service's (SHERPA-9, SHERPA-16)
- `config/config.exs`, `config/runtime.exs` — the lab's entries, and the
  environment's `SHERPA_URL`, `SHERPA_VOICES` and `SHERPA_MODEL_DIR`
  (SHERPA-4, SHERPA-7, SHERPA-15)

## Tests

- `test/voice_assistant/speech/tts/sherpa_test.exs` (SHERPA-3, SHERPA-4, SHERPA-5, SHERPA-8, SHERPA-13, SHERPA-14) — the request built against an in-process `Plug`: the clause, the voice, its speed and its speaker as JSON with no key on it, and each of them left out when it is not configured; the audio at the rate the answer's own header names, brought to the transport's 16 kHz; an answer that is not a WAV and one whose audio is not PCM16 mono each come back as an error rather than a raise; and opening asks the service who it is, a service that does not answer being a stage naming itself and the address.
- `test/voice_assistant/speech/stt/sherpa_test.exs` (SHERPA-6, SHERPA-7, SHERPA-8, SHERPA-13, SHERPA-14, SHERPA-17) — the request built against an in-process `Plug`: one buffer of PCM16 16 kHz mono posted with the configured model, no key on it and no proxy handed to it, and the transcript parsed out of the answer; the pacing settings reach the stage; a hypothesis is posted marked as one and a final is not, and a hypothesis the service answered with an empty transcript becomes no hypothesis at all; and a service that does not answer, an HTTP error and an unexpected payload each come back as an error.
- `test/voice_assistant/vad_silero_test.exs` (TURN-13, SHERPA-9, SHERPA-10, SHERPA-11, SHERPA-12, SHERPA-13, SHERPA-16) — against an in-process `Plug`: a frame is scored through the windows it completes, a verdict arrives on the frame that completed its window, onset and end follow the score with the same confirmation and silence windows as the energy detector, a detector is opened under a session that the service is told to drop when it ends, a service that does not answer is an error naming the stage, the call's own detector is the configured one, and the detector a call runs when none is named is the service's (SHERPA-16).
- `test/voice_assistant/deploy_test.exs` (SHERPA-1) — reads the shipped unit, installer and requirements and asserts the shape the deployment requirements name (`specs/deploy.md`, DEPLOY-14 to DEPLOY-18).
- `test/voice_assistant/lab_test.exs` (SHERPA-15) — the tree's own configuration offers the service beside its vendors, with the voices `SHERPA_VOICES` names, and a choice made on a page reaches the stage as that provider.
- No test: SHERPA-2 — the endpoints are the service's own, written in Python and not exercised by the suite: what the app must make of each answer is SHERPA-3 to SHERPA-13, tested against a `Plug`.
- No test: SHERPA-17's half of it — that the service drops a hypothesis it cannot start is in the endpoint (SHERPA-2), which the suite does not run; what the app is required to make of the answer it gives back is tested above.
