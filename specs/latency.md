# Latency budget

Status: Draft

The audio path is held to numbers, because latency is the difference between a
voice assistant and a novelty: a reply that takes three seconds to start has
already broken the conversation, however good its content. The budget below is
what the pipeline must meet, measured on this machine from the end of the user's
speech to the first audio frame out, and from the user talking over the
assistant to the assistant going quiet. Both are measured by the harness
(`specs/harness.md`, HARNESS) over checked-in fixtures and with fake providers
carrying configured delays, so the numbers are a property of the pipeline rather
than of whichever vendor answered fast that afternoon. A requirement here is
enforced by a test that fails, not a dashboard nobody reads.

## Requirements

- **LAT-1** The time from end of speech detected to the first outbound audio
  frame is at most 800 ms at p95 over the fixture set.
- **LAT-2** The time from a barge-in detected to the outbound stream going quiet
  is at most 150 ms.
- **LAT-3** The longest silence between two clauses of one reply is at most 500
  ms.
- **LAT-4** A stage that exceeds its own configured budget is logged as a
  violation naming the stage, the utterance and the measured value, and the
  utterance is still completed.
- **LAT-5** A tool call that has run longer than 1500 ms is covered by spoken
  filler before it finishes, so the user is not left in silence.
- **LAT-6** The harness measures LAT-1 to LAT-3 through the production pipeline,
  real voice-activity detection and real frame encoding, with the providers
  faked and no network.
- **LAT-7** A measurement over its threshold fails the suite; the budget is not
  reported as advice.
- **LAT-8** The measured values of the last harness run are written into the
  commit message of any change that touches the audio path.

## Configuration

Each budget is configuration with its default named here, so a slower machine
can raise one deliberately, with the spec updated in the same change:

- `:stt_budget_ms` (250), `:llm_budget_ms` (400), `:tts_budget_ms` (150) —
  per-stage, for LAT-4: the three are LAT-1's 800 ms divided between the stages
  that spend it, so a stage over its own share is the one that broke the path's
  budget. They are tripwires and not targets — a stage over its share is logged
  and the utterance still completes — and a call whose vendor is slower than
  its share says so every time it is.
- `:first_audio_p95_ms` (800) — LAT-1
- `:barge_in_silence_ms` (150) — LAT-2
- `:clause_gap_ms` (500) — LAT-3
- `:tool_filler_after_ms` (1500) — LAT-5

## Out of scope

- Latency on the user's own network, or across the internet: the numbers are
  measured in the same place the tests run.
- The time to first audio of the *first* clause when the model is slow: that is
  LAT-1, and filler is what buys it.

## Tests

- `test/voice_assistant/call_test.exs` (LAT-3, LAT-4) — the silence between two
  clauses of one reply stays under `:clause_gap_ms`, and a stage that exceeds its
  own configured budget is logged as a violation naming the stage, the utterance
  and the measured value while the utterance is still completed.
- No test: LAT-1, LAT-2, LAT-5 to LAT-8 — the harness that measures the first
  audio and the barge-in silence through the whole pipeline and fails the suite
  is phase 6, with barge-in itself in phase 5; LAT-5's filler needs a tool slow
  enough to need one, and the first tool touches nothing and answers at once
  (`specs/plans/build-order.md`).
