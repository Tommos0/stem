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

## Requirements

- **TURN-1** A call is in exactly one state: `idle`, `listening`, `thinking` or
  `speaking`.
- **TURN-2** Every state change is sent to the client as a control event and
  written to the call's transcript.
- **TURN-3** Speech onset and end are decided by voice-activity detection on the
  inbound stream, where end of speech is a configured window of silence.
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

## Terms

- **Barge-in** — the user starting to speak while the assistant is speaking or
  thinking, which cancels what is in flight.

## Configuration

- `:end_of_speech_silence_ms` — the silence window that ends an utterance
  (TURN-3)
- `:barge_in_energy_threshold` — the level that counts as speech rather than
  noise (TURN-3)
- `:idle_timeout_ms` — TURN-9

## Out of scope

- A wake word, or any phrase that starts a call: a call starts when the user
  opens the page and enables the microphone.
- More than one speaker, and telling speakers apart.
- Backchannels ("mm-hm") the assistant emits while the user talks.

## Tests

- No test: TURN-1 to TURN-9 — no code yet; the state machine is phase 2 and
  barge-in end to end is phase 5 (`specs/plans/build-order.md`).
