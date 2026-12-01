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

**Phases 1 to 4 are in** (`specs/plans/build-order.md`). What runs today: one
WebSocket per call carrying PCM16 both ways, server-side voice-activity detection
and the call's four states, streaming speech to text, a streaming model whose
reply is cut into clauses and spoken as it is written, so the first clause is
being spoken before the model has finished, and one tool — the clock — that the
model may call when the user's grant covers its capability. Every stage of a turn
is a child of the utterance, so a barge-in takes the whole turn with it. Phases 5
to 8 build the rest: barge-in asserted end to end, the latency harness as a gate,
the transcript and access, and more tools.

Six **stage lab** pages run one stage, or one adjacent pair, each —
`/lab/detection`, `/lab/stt`, `/lab/stt-llm`, `/lab/llm`, `/lab/tts` and
`/lab/llm-tts` (`specs/lab.md`). They dial the same socket and drive the same
call process as the full page and differ only in which stages they open, so when
nothing comes out of the pipeline, the page says which stage went quiet. Each
offers a vendor and model picker per stage it runs.

**The 800 ms target is not met on a live call yet.** Measured against the real
vendors — OpenRouter's `gpt-4o-mini` and Groq's speech endpoint — the first audio
came 1689 ms after the model's request: 877 ms to the model's first token, then
~740 ms for Groq to synthesize the first clause. The requirement's own budget is
asserted over fixtures, and the harness that does that is phase 6, so that figure
is what a real call costs rather than a regression (`specs/plans/build-order.md`,
phase 4).

The legacy batch pipeline this replaced — `POST /api/round`,
record-upload-wait-download — is preserved on the git branch `legacy`; its
provider adapters and its `plug:` test seam are worth porting.

## Stack

- **Elixir / Phoenix**, one process per call, one supervised process per
  utterance, so barge-in is a subtree shutdown rather than a flag
- **Transport**: one WebSocket per call, binary PCM16 16 kHz mono both ways; the
  browser does acoustic echo cancellation. WebRTC is deliberately out of scope
  for v1 (`specs/transport.md`)
- **STT / LLM / TTS**: each a behaviour with streaming, cancellable stages, so
  the providers are configuration — Groq for transcription and speech, OpenRouter
  for the model (`specs/providers.md`); each provider speaks a vendor's HTTP API
  and nothing more, so one of the same shape is a configuration change
- **No database**, no Ecto: a session's transcript is an append-only NDJSON log,
  and a call leaves the audio it was given and produced beside it
  (`specs/conversation.md`, `specs/recording.md`)

## Getting started

```sh
mix setup          # deps and assets
mix phx.server     # http://localhost:4010 in dev
```

Then open http://localhost:4010, click the mic and speak. `localhost` counts as a
secure context, so the browser allows microphone access; on any other host you
need HTTPS.

`mix phx.server` is also what the machine's own systemd user manager can run for
you, so the server starts at boot and comes back if it dies (`specs/deploy.md`):

```sh
deploy/install-service           # needs no root
```

Then:

```sh
systemctl --user status stem     # is it up?
systemctl --user restart stem    # after a change to mix.exs or the config
systemctl --user stop stem       # a deliberate stop stays stopped
journalctl --user -u stem -f     # what it has been saying
```

It runs in `dev` from this directory and takes its keys from `.env` like any
other run, so a chat that starts `mix phx.server` here by hand will find
http://localhost:4010 taken. Whether it starts at boot is the machine's own
setting (`loginctl enable-linger $USER`, which `deploy/install-service` reports).

The page shows the session you were last in and lists the ones before it, so
clicking the mic continues that conversation rather than starting a new one;
**New session** begins another. Everything said is kept, and so is what each
call was given and produced — the audio, every partial hypothesis, the messages
the model was asked with and each stage's measured time — under
`~/.local/share/voice_assistant`, one directory per session
(`config/config.exs`'s `data_dir` overrides it). That is for a later look at a
call: a word the recogniser never heard, a clause cut too short, a prompt to
revisit.

Speech to text and the voice are the local speech service's parakeet and local
voices, which need no key at all (`specs/sherpa.md`, PROV-15) — start the service
as below and the one key a call needs is the model's. A key is environment rather
than code: it is read in `config/runtime.exs` at boot, so a server that is
already running does not see a later change.

```sh
OPENROUTER_API_KEY=… mix phx.server
```

The variable is named for the vendor — `OPENROUTER_API_KEY` for the model,
`GROQ_API_KEY` for speech in and out once a stage is pointed back at that vendor
(`config/runtime.exs`). Nothing loads a `.env` file, no key is ever committed,
and without one the stage fails its utterance with a message naming it while the
call carries on.

### A local voice, with no vendor and no key

Piper is a local speech engine with an HTTP service in front of it, and it is one
of the synthesis vendors a lab page offers (`specs/piper.md`). The app installs
nothing and starts nothing: Piper is a program on the machine, run as a service
of its own, and the app only speaks to the address it listens on. Install it
into a directory of its own, with the voices this machine should have:

```sh
PIPER_HOME=${PIPER_HOME:-$HOME/.local/share/piper}
python3 -m venv "$PIPER_HOME/venv"
"$PIPER_HOME/venv/bin/python" -m pip install 'piper-tts[http]'
"$PIPER_HOME/venv/bin/python" -m piper.download_voices \
  --download-dir "$PIPER_HOME/voices" nl_NL-mls-medium en_US-lessac-medium
```

`deploy/piper.service` is the unit that runs it: it names the voice the service
loads at start, the address (`127.0.0.1:5000`), and the directory the voices
were downloaded into. Install it with that directory substituted, the way the
dev server's unit is installed:

```sh
sed "s|@PIPER_HOME@|$PIPER_HOME|g" deploy/piper.service \
  >"${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/piper.service"
systemctl --user daemon-reload && systemctl --user enable --now piper
```

A voice a request names is loaded when it is asked for, so the log is where a
voice that is not found shows up, and where the voice it started with is:

```sh
journalctl --user -u piper -f
```

Then open http://localhost:4010/lab/tts, pick Piper, and what is in the text box
is spoken by the service. Which voices the picker offers is the machine's own
list, so a server started with
`PIPER_VOICES=nl_NL-mls-medium,en_US-lessac-medium` offers exactly those, and
`PIPER_URL` moves the address when the service is not on
`http://127.0.0.1:5000`.

A call speaks with it once the `:tts` stage is pointed at it, which is a
configuration change — and one to make with a number in hand: the service answers
with a clause's whole audio, so the silence between two clauses is one clause's
synthesis, and that is the gap `specs/latency.md` (LAT-3) bounds at 500 ms. A
medium voice is 22.05 kHz; whether it fits is measured on the machine that will
run it, not assumed, and it has not been measured here.

## The local speech service

sherpa-onnx is a local runtime that recognises speech with parakeet, speaks with
piper voices and scores voice activity with silero (`specs/sherpa.md`). Like
Piper it is a program on the machine, run as a service of its own on
`127.0.0.1:5001`; the app installs, starts and supervises none of it.

Install it into a directory of its own — `deploy/install-sherpa` makes the
virtual environment from `deploy/sherpa/requirements.txt`, writes the unit with
that root substituted, and starts it:

```sh
deploy/install-sherpa
```

The models are a choice and are not downloaded for you. The parakeet transducer
and silero's own model come from the sherpa-onnx releases:

```sh
SHERPA_HOME=${SHERPA_HOME:-$HOME/.local/share/sherpa}
base=https://github.com/k2-fsa/sherpa-onnx/releases/download

curl -fL -o "$SHERPA_HOME/models/silero_vad.onnx" \
  "$base/asr-models/silero_vad.onnx"
curl -fL -o /tmp/parakeet.tar.bz2 \
  "$base/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2"
tar -xjf /tmp/parakeet.tar.bz2 -C "$SHERPA_HOME/models"

curl -fL -o /tmp/voice.tar.bz2 \
  "$base/tts-models/vits-piper-nl_NL-alex-medium.tar.bz2"
tar -xjf /tmp/voice.tar.bz2 -C "$SHERPA_HOME/voices"
```

A piper voice is a directory of its own, and its name in the app is its model
file's: `nl_NL-alex-medium` above, which is also what `SHERPA_VOICES` names for
the lab's picker. A voice installed while the service runs is offered on the next
request, so only a voice it does not have at all needs a restart.

The service says what it loaded when it starts, and every request after that:

```sh
journalctl --user -u sherpa -f
curl http://127.0.0.1:5001/info
```

Then open http://localhost:4010/lab/stt, http://localhost:4010/lab/tts or
http://localhost:4010/lab/vad and pick the service's entry — Parakeet, sherpa, or
the model-based detector. `SHERPA_URL` moves the address when the service is not
on `http://127.0.0.1:5001`, and `SHERPA_MODEL_DIR` moves where it looks for its
models.

A call runs with any of it once the `:stt`, `:tts` or `:vad` stage is pointed at
it, which is a configuration change — and one to make with a number in hand: this
service is as fast as the machine, a clause is still answered whole, and the
detector is asked about every 32 ms of audio, which is a request per window. What
it measured on this machine is in the commit that added it.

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
