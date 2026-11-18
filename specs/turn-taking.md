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

- `test/voice_assistant/call_test.exs` (TURN-1, TURN-2, TURN-3, TURN-4, TURN-5, TURN-8) — the four states and the events that announce them, speech moving the call between them, barge-in out of both `speaking` and `thinking`, and the echo loop settling back to `listening` instead of transcribing its own output.
- `test/voice_assistant/vad_test.exs` (TURN-3) — onset, the silence window that ends an utterance, and the pause inside it that must not.
- No test: TURN-6, TURN-7 — what an interrupted reply leaves behind is a question about the transcript, which arrives in phase 7 (`specs/conversation.md`, CONV-3); there is nothing yet to leave a mark in.
- No test: TURN-9 — the idle timeout is implemented (`lib/voice_assistant/call.ex`) but a test waits out a real timeout or reaches into a timer, so it gets its short configured value with the rest of the harness (phase 6, `specs/harness.md`).
