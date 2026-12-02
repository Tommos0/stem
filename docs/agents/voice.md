# Voice notes

## Piper on this machine

The local voice is installed on this machine and runs as a systemd user service
of its own (`deploy/piper.service`, `specs/deploy.md`, DEPLOY-8 to DEPLOY-12):
`piper.service` listening on `127.0.0.1:5000`, its installation in
`~/.local/share/piper` — a venv in `venv/`, the voices in `voices/` — started
with `nl_NL-mls-medium` and answering for any voice in that directory. `GET
/info` says which voice it has loaded and how many speakers it has, and
`journalctl --user -u piper -f` says which voice a request named and whether it
was found. `PIPER_VOICES` in the project's `.env` is what the lab page's picker
offers, so it has to name the voices this directory holds.

Measured through the provider against that service (a probe of the shape of
`dev/probe_piper.exs`, one clause of 63 characters, so no clause cut):

| voice | first frame | clause done |
| --- | --- | --- |
| `nl_NL-mls-medium`, warm | 365–430 ms | 440–473 ms |
| `nl_NL-mls-medium`, first clause after start | 474–496 ms | 508–541 ms |
| `en_US-lessac-medium`, first clause after start | 665–1000 ms | 686–1024 ms |

Each row is the range over the runs taken so far, minutes apart. The spread is
machine load and not the voice — synthesis is CPU-bound, and the slower run of
each row was taken while the box was also running the suite — so a number here
is only as good as the machine being otherwise idle.

The service answers a clause's whole WAV, so the first frame *is* the clause's
synthesis. That is **not** the silence between two clauses, which is what this
file said for a while and what a clause-answered-whole vendor makes easy to
assume: `Utterance.pump/2` writes the socket one frame per `:frame_ms`, so a burst
of a clause's audio is held and played while the next clause is synthesized.
Measured through the production call on this machine, the longest gap between two
frames is 25–35 ms for both local voices at clauses of 14 to 237 characters —
115 ms at worst, which is machine scheduling and not the voice — against
`LAT-3`'s 500 ms. What the local voice spends is `LAT-1`'s first clause —
bounded by `:clause_max_chars` and its own rate, about 550 ms at 80 characters —
and its cold start, 1.3 to 3.1 s for the first clause after a service starts
while it loads its model. `:tts_budget_ms` was 300, sized on a vendor's first
frame, which reported every clause of a normal length (426–542 ms); a local
voice now declares 600 for its stage and a vendor 300 (`LAT-9`), so the tripwire
reports the cold start and a clause past `:clause_max_chars` rather than every
clause. A call is given the local voice by default; what has to be arranged is
the warm-up (`specs/piper.md`, LAT-8, and phase 9 of
`specs/plans/build-order.md`).

Topic notes for the audio path. The requirements are in `specs/pipeline.md`,
`specs/latency.md`, `specs/turn-taking.md` and `specs/transport.md`; this is the
practical knowledge that does not belong in a requirement.

## The budget, and what spends it

Under 1500 ms end to end at p95 (`LAT-1`) is roughly, measured on a live call
(`dev/probe_reply.exs`, `:clause_max_chars` 30 to 100):

| Stage | What it takes |
| --- | --- |
| end-of-speech detection | before the clock, not in it: `:silence_ms` (1200) passes first |
| speech to text final | 150–250 ms, and 215 ms per second of speech for the local recogniser |
| model first token | 760–960 ms, and this is the variable one |
| the first clause's synthesis | 426–742 ms for a local voice; ~260 ms for a vendor's first frame |
| the clause's cut and the playout lead | ~60 ms (`:playout_lead_ms`) |

The rows add up past the budget on the shipped configuration — 1502 to 2018 ms
for a one-second utterance against 1500, which `specs/latency.md` says and says
what would buy back: the recogniser's final off the critical path. The
second trap is that a vendor's "streaming" often means "sends the answer in
chunks after it has computed all of it" — measure time to *first* event, per
provider, and write it down. A stage that only ever emits one event is not
streaming however it is documented.

## Voice-activity detection

- Energy (RMS) over 20 ms frames, with a noise floor estimated from the first
  half-second, is enough for a quiet room and is what phase 2 starts with. It
  fails in a café; a tiny VAD model is the upgrade, and it goes behind the same
  interface.
- Hysteresis matters more than the threshold: speech starts only after the level
  has stayed above a high bar for `:onset_confirm_ms`, and ends when it stays
  under a lower bar for the whole silence window. One threshold gives you a
  stutter that starts and ends an utterance on the same breath; one frame gives
  you a keypress in the transcript (`TURN-10`).
- An onset is confirmed, not assumed, and confirmation must not cost a syllable:
  the frames of the `:pre_roll_ms` before it are the utterance's first audio, so
  the consonant that announced the speech is inside what is transcribed. The
  pre-roll is also why a quiet call holds a bounded amount of audio and not an
  unbounded one — only that window is kept between utterances.
- The other half of the gate is at the end (`TURN-11`): an utterance with less
  than `:min_utterance_ms` above the threshold is dropped, its stage stopped
  rather than closed, so no vendor is asked for a final. That, and not the
  threshold, is what keeps a cough out of the transcript.
- Never let the assistant's own output reach the detector (`TURN-8`). Two
  guards, and neither is enough alone. The browser's echo cancellation is the
  first (`XPORT-7`), but a constraint is a request: read
  `track.getSettings().echoCancellation` back and say so in the log
  (`XPORT-11`), because a Linux/Chrome combination that ignores it silently is
  how a call ends up transcribing itself. The second is the gate in
  `VoiceAssistant.Echo` (`TURN-14` to `TURN-18`): the call keeps the levels of
  the frames it wrote and estimates what they are at the microphone, and a frame
  under `:echo_margin` times that estimate reaches the detector as silence
  (`Audio.muted/1`) — not dropped, so the record and the level trace still hold
  the real audio. The estimate is measured from what comes back
  (`:echo_ratio_max` is the worst case assumed before anything is), so a page
  whose cancellation runs has a bar a normal voice clears and one without it
  needs a voice louder than its speaker.
- Barge-in and the gate pull against each other, and the tests say where the
  line is: a test that barges in feeds `TestAudio.barge_in/1`, louder than the
  reply's own audio, because a frame at the level of the playout is
  indistinguishable from echo (`TURN-16`, `TURN-17`).
- Headset vs. speaker is the difference between working and not. Test on a
  laptop's own speakers, which is the worst case a user will actually have.

## Resampling and framing

- `getUserMedia` gives 48 kHz (usually) and the vendor wants 16 kHz mono. Use an
  `AudioWorklet`, not `ScriptProcessorNode` (deprecated, and it glitches). Ask
  the `AudioContext` for 16 kHz and let the browser's resampler do the work;
  when a browser refuses the option, low-pass at the input rate and read it at
  fractional positions — dropping every third sample folds everything above
  8 kHz into the speech band, which is heard as a loud metal buzz over the
  voice, not as a subtle loss.
- Give the capture worklet one output and connect it through a zero gain to the
  destination: a node with no outputs is not guaranteed to be pulled in every
  browser, and an unpulled one sends no frames at all.
- Frame at 20 ms for both VAD and the socket (`XPORT-2` allows up to 100 ms).
  100 ms frames put 100 ms of detection grain in front of `LAT-2`'s 150 ms, and
  the finer pacing keeps the playback queue smooth.
- Count the silence window in the milliseconds of audio received, not per
  frame: the server accepts any frame up to 100 ms, so a window counted per
  frame is four seconds long for a browser that sends 100 ms frames.
- Keep the sample rate in one place. A pipeline that mixes 16 kHz and 44.1 kHz
  produces the "chipmunk" sound and a bug report that says "the voice is wrong".

## Speech to text

- Whisper's API is not streaming. Streaming *behaviour* comes from re-sending a
  rolling window and taking the stable prefix of the two hypotheses as the
  partial — cheap in requests, and it means the last syllable is only in the
  final.
- The tail of an utterance is the part that gets lost: keep sending a little
  audio past the end of speech, or "okay" becomes "o".
- Every vendor returns a different envelope; parse into one internal event shape
  and let the adapter hold the difference. Test the adapter against an
  in-process `Plug` with a recorded payload (`HARNESS-6`, `HARNESS-7`).

## Text to speech

- Synthesize per clause, not per reply (`PIPE-4`). The first clause out is the
  whole of `LAT-1`.
- Read the vendor's answer as it is written, not once it is complete
  (`PROV-12`): a provider hands the stage each stretch of the clause's audio
  through the sink it is given as the bytes arrive, and the stage frames them
  there. The provider, not the stage, brings the vendor's rate to the
  transport's.
- Chunk on sentence ends, then split long sentences at commas. Never split a
  number, a URL or a code word — a paused "one hundred" and "fifty" is worse
  than a long clause.
- A cancellation mid-clause means the stream is abandoned, not read to the end
  (`PIPE-6`): a closed socket, not an ignored one, or the vendor bills the
  rest.
- Autoplay: the reply is played programmatically, so the page needs a user
  gesture before the first reply or Chrome and Safari refuse. Clicking the mic
  counts — keep that as the only way a call starts.

## Cancellation and barge-in

- Model it as structure (`PIPE-2`): the utterance supervisor shuts its children
  down, sends `:DOWN` up, and the call process learns about it in one message.
  A `:cancel` message that each stage checks between chunks is how a stage ends
  up still talking 400 ms later.
- The outbound path also has to stop *at the browser*: a queue of already-sent
  frames keeps playing after the server has stopped. Tag frames with the
  utterance, and have the client drop them when the state stops being
  `speaking` — otherwise `LAT-2` is met on the server and missed in the room.

## Things that will bite

- `mix phx.server` and a stuck socket: a call process that dies takes its
  transcript with it unless it wrote as it went (`CONV-3`).
- The state machine is the place to look when something "sometimes" works. Log
  every transition (`TURN-2`) and read the log before believing a hypothesis.
- Do not tune thresholds against a live vendor. Tune against fixtures
  (`HARNESS-3`), or the number you find is the network's.
