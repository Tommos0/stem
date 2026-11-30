# Turn taking

Status: Draft

A call is a conversation, and what makes it feel like one is that the user can
talk whenever they like. This spec owns the four states a call is in, what
moves it between them, and what an interrupted reply leaves behind. The rule
that matters is barge-in: the moment the user's voice is detected while the
assistant is speaking, everything in flight for that utterance is cancelled,
structurally (`specs/pipeline.md`, PIPE-2), and the audio stops at once
(`specs/latency.md`, LAT-2). The awkward part is what interruption does to the
record: a reply that was half spoken must not be in the transcript as though it
had been said in full, or the next turn is answering something the user never
heard.

What makes this hard on the way in is noise. An energy threshold on its own says
"speech" to a door, a cough or a keypress, and everything downstream is paid for
it: a request to a vendor, a transcript, a spoken reply, and a reply cut off
mid-word the moment the next sound arrives. So an onset is confirmed rather than
assumed — a run of audio has to hold above the threshold long enough to be a
voice, its first frames are kept so that confirming it costs no syllable — and
an utterance that never grows past the shortest thing worth transcribing is
dropped before any request reaches a provider.

What is kept between two utterances has the same problem at a smaller scale. A
fixed window of audio cannot be all that is kept, because the audio such a window
drops is audio the call has not heard: a word shorter than the confirmation
window, or one spoken after a pause longer than the pre-roll, falls outside it,
and no vendor is ever asked about it. So the audio kept between utterances is the
pre-roll and, in front of it, the audio the detector did not call silence. And
the window that ends an utterance is long enough for a caller to think in the
middle of a sentence: a clause break is not the end of a turn.

## Requirements

- **TURN-1** A call is in exactly one state: `idle`, `listening`, `thinking` or
  `speaking`.
- **TURN-2** Every state change is sent to the client as a control event and
  written to the call's transcript.
- **TURN-3** Speech onset and end are decided by voice-activity detection on the
  inbound stream, where end of speech is a configured window of silence, longer
  than a pause a speaker leaves inside a sentence: a clause break is not the end
  of a turn.
- **TURN-4** Speech detected while `speaking` is a barge-in: outbound playout
  stops, the utterance's subtree is shut down, and the call enters `listening`
  on the new speech.
- **TURN-5** Speech detected while `thinking` is a barge-in and shuts down the
  model and synthesis stages of that utterance.
- **TURN-6** A reply cut short by barge-in stays in the transcript marked
  interrupted, recording which clauses were spoken.
- **TURN-7** An utterance shut down before any of its audio was played writes no
  assistant turn to the transcript.
- **TURN-8** The assistant's own outbound audio is not used as input to
  voice-activity detection, and it is not transcribed.
- **TURN-9** A call with no speech for a configured idle timeout ends, and its
  end is written to the transcript with its reason.
- **TURN-10** Speech starts only after `:onset_confirm_ms` of consecutive audio
  above the speech threshold, and the audio before that confirmation, up to
  `:pre_roll_ms`, is the utterance's first audio.
- **TURN-11** An utterance holding less than `:min_utterance_ms` of audio above
  the speech threshold is discarded when the silence window ends: its stage is
  stopped rather than closed, no transcript is emitted, and the call stays
  listening.
- **TURN-12** The audio held between two utterances loses no audio the detector
  did not call silence: the newest `:pre_roll_ms` of it is kept whatever its
  level, and in front of it every frame above `:end_threshold`, up to `:hold_ms`
  of audio in all.
- **TURN-13** The voice-activity detector a call runs is configuration — the
  level-based detector on the inbound frames, or a model-based one that scores
  them (`specs/sherpa.md`, SHERPA-9) — and the level-based one is what a call
  runs when none is named.

## Terms

- **Barge-in** — the user starting to speak while the assistant is speaking or
  thinking, which cancels what is in flight.
- **Onset confirmation** — the run of audio above the speech threshold that has
  to accumulate before the detector calls it speech.
- **Pre-roll** — the frames kept from just before a confirmed onset, so the
  utterance starts where the sound did rather than where it was believed.
- **Hold** — the audio kept between two utterances beyond the pre-roll: the
  frames the detector did not call silence, so that a word the pre-roll missed is
  still the next utterance's first audio.

## Configuration

- `:speech_threshold` — the level a frame clears to count as speech rather than
  noise (TURN-3)
- `:end_threshold` — the level below which a frame counts as silence, lower so
  that one threshold does not start and end an utterance on the same breath
  (TURN-3)
- `:silence_ms` — 1200 (TURN-3), longer than the longest pause a speaker leaves
  inside a sentence: the recorded sample's pauses are 1080 ms and 1140 ms
  (`test/fixtures/jfk`, where they are recorded), so one sentence of it is one
  utterance rather than three. The price is a reply that waits that much longer,
  and it is a trade rather than a budget: the budget starts at the end of speech
  detected (`specs/latency.md`, LAT-1). The suite's own window is 100 ms
  (`config/test.exs`, where the tests speak in milliseconds), so the suite holds
  the rule at whatever window it is given; the shipped value against real speech
  is measured by `dev/probe_stt_sample.exs`, which needs a vendor and a key
  (`specs/harness.md`, HARNESS-5)
- `:hold_ms` — 1000 (TURN-12), longer than a word, so a word the confirmation
  missed is still transcribed, and bounded, so a room whose level sits between
  the two thresholds cannot grow a quiet call's audio without end
- `:onset_confirm_ms` — 120 (TURN-10), chosen to sit inside `:barge_in_silence_ms`
  of 150 (`specs/latency.md`, LAT-2): detection may not spend the whole budget
  before the outbound stream has even been told to stop
- `:pre_roll_ms` — 300 (TURN-10), more than a confirmation window, so the
  consonant that started the utterance is inside the audio that is transcribed
- `:min_utterance_ms` — 240 (TURN-11), the shortest run of speech worth a
  request to a provider
- `:idle_timeout_ms` — TURN-9
- `:provider` — the detector a call runs (TURN-13): `VoiceAssistant.VAD.Energy`
  by default, or `VoiceAssistant.VAD.Silero`, whose own defaults lie under the
  shared windows above (`specs/sherpa.md`, SHERPA-10)

## Out of scope

- A wake word, or any phrase that starts a call: a call starts when the user
  opens the page and enables the microphone.
- More than one speaker, and telling speakers apart.
- Backchannels ("mm-hm") the assistant emits while the user talks.

## Tests

- `test/voice_assistant/call_test.exs` (TURN-1, TURN-2, TURN-3, TURN-4, TURN-5, TURN-8, TURN-10, TURN-11, TURN-12) — the four states and the events that announce them, speech moving the call between them, barge-in out of both `speaking` and `thinking`, the echo loop settling back to `listening` instead of transcribing its own output, the pre-roll inside the audio a confirmed utterance sends, an utterance too short to count leaving no stage, no transcript and no reply, the audio held between two utterances losing only silence and being bounded, and the recorded sample (`test/fixtures/jfk`) reaching a stage as one utterance at the shipped window.
- `test/voice_assistant/vad_test.exs` (TURN-3, TURN-10) — onset only after the confirmation window, a run shorter than it that never starts speech, the silence window that ends an utterance, and the pause inside it that must not.
- No test: TURN-6, TURN-7 — what an interrupted reply leaves behind is a question about the transcript, which arrives in phase 7 (`specs/conversation.md`, CONV-3); there is nothing yet to leave a mark in.
- No test: TURN-9 — the idle timeout is implemented (`lib/voice_assistant/call.ex`) but a test waits out a real timeout or reaches into a timer, so it gets its short configured value with the rest of the harness (phase 6, `specs/harness.md`).
