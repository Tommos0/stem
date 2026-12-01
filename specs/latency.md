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

The first-audio budget is sized on what a live call costs rather than on what
would be pleasant: the model's first token measures 0.76 to 0.96 s and the
first frame of a clause about 0.26 s after synthesis is handed it, with the
clause length anywhere from 30 to 100 characters (`dev/probe_reply.exs`, a
developer tool that uses the network and the keys). A tighter number was met
only with the vendors faked. What the budget enforces is that nothing *else* is
added to that path — and that is what fails the suite when a change spends
latency it did not have to.

## Requirements

- **LAT-1** The time from end of speech detected to the first outbound audio
  frame is at most 1500 ms at p95 over the fixture set.
- **LAT-2** The time from a barge-in detected to the outbound stream going quiet
  is at most 150 ms.
- **LAT-3** The longest silence between two clauses of one reply is at most 500
  ms, measured as the longest gap between two outbound audio frames — which is
  the silence the page plays, the frames being written at the rate they play
  (XPORT-9).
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

A clause answered whole is not a gap. A vendor that answers a clause as one WAV
— the local voices do (`specs/piper.md`, `specs/sherpa.md`) — hands the stage
that clause's audio in a burst, and the socket writes it one frame per
`:frame_ms`, so the clause is still playing while the next one is synthesized and
the silence between them is the time to the next clause's first frame rather than
its whole synthesis. Measured through the production call on this machine it is
25 to 35 ms for both local voices at clauses of 14 to 237 characters, 115 ms at
worst over the runs taken, against this requirement's 500 ms (`LAT-8`). What a local voice spends is therefore LAT-1's first clause — a
clause is at most `:clause_max_chars` long, so bounded by its synthesis of about
550 ms, and 1.3 to 3.1 s cold until the service has loaded its model — and not
LAT-3.

That is also why a local voice trips LAT-4 on every clause of a normal length:
`:tts_budget_ms` is sized on a vendor's first frame (about 260 ms), where a
clause answered whole is counted when its last frame arrives, at 426 to 542 ms
for 66 to 82 characters. The tripwire is doing its job and the utterance still
completes. A machine that runs only local voices may raise its share
deliberately, in a change that says so here.

The shipped default is that case: the tree points `:stt` and `:tts` at the
service (PROV-15), so a normal call listens with parakeet and speaks with a local
voice, and a clause of a normal reply costs it 426 to 542 ms. `:tts_budget_ms` is
therefore 600 here — raised in the change that made the local voice the default,
which is what this section asks of a machine that has settled on one. 600 holds a
whole clause of a clause's length with headroom and still trips on the first
clause after the service starts, 1.3 to 3.1 s, which is the case the tripwire is
for. What the default spends is LAT-1's first clause — about 550 ms at
`:clause_max_chars` 80 warm, and the cold start above — and not LAT-3, which the
local voices measured at 25 to 35 ms over the runs taken.

Speech to text is the service's recogniser too (PROV-15), and what it costs is a
share of how long the user spoke rather than a fixed number: the utterance is
decoded once more when the speech ends, at about 215 ms per second of audio
measured on this machine, so five seconds of speech put about 1.1 s between the
end of speech and the final — most of LAT-1's 1500 ms. `:stt_budget_ms` is 1200
here, raised in the change that measured this: sized for a vendor's 150 to 250 ms
it would report every utterance past two seconds, and 1200 holds five seconds of
speech with headroom while still tripping past about five and a half. That is a
cost of the local recogniser and not of the pipeline, and it is
why its hypotheses are paced at three seconds (SHERPA-7) and why they never
queue in front of the final (SHERPA-17), so that the decode the turn waits for is
the only one it waits for.

Voice activity is the service's too (SHERPA-16), and its verdict arrives at most
one model window behind the audio it was given — 32 ms (`specs/sherpa.md`,
SHERPA-12) — so end of speech, where LAT-1's clock starts, moves by at most that
much plus the service's own answer to a window. That answer is not measured yet:
the harness that would is the build order's phase 6 (`LAT-6`).

## Configuration

Each budget is configuration with its default named here, so a slower machine
can raise one deliberately, with the spec updated in the same change:

- `:stt_budget_ms` (1200), `:llm_budget_ms` (750), `:tts_budget_ms` (600) —
  per-stage, for LAT-4: each is sized on what its stage costs on a live call —
  the local recogniser's 215 ms per second of audio, so 1200 holds five seconds
  of speech, the model's 760 to 960 ms first token, and one
  whole clause of synthesis, 426 to 542 ms measured on this machine for 66 to 82
  characters — so a stage over its own share is the one that broke the path's
  budget. Synthesis is the share that is no longer LAT-1's 1500 ms divided three
  ways: a local voice answers a clause whole, and 300 ms would report every
  clause of a normal reply (PROV-15). LAT-1 is measured over the whole path, and
  these are tripwires rather than a division that has to add up. They are
  tripwires and not targets — a stage over its share is logged
  and the utterance still completes — and a call whose vendor is slower than
  its share says so every time it is. A machine pointed at a vendor's recogniser
  brings `:stt_budget_ms` back down: 450 was that vendor's 150 to 250 ms with
  room.
- `:first_audio_p95_ms` (1500) — LAT-1
- `:barge_in_silence_ms` (150) — LAT-2
- `:clause_gap_ms` (500) — LAT-3
- `:tool_filler_after_ms` (1500) — LAT-5
- `:clause_max_chars` (80) — the length a clause may reach before it is cut at a
  comma or a word boundary rather than waiting for a sentence end
  (`specs/pipeline.md`, PIPE-10). It is the only budget here that bounds the
  model rather than measuring it: it is LAT-1's share of the model's writing,
  and it also bounds the first clause's synthesis, a clause answered whole
  costing its speaker's rate times this length.
- `:clause_min_chars` (16) — the shortest clause a comma may end. Shorter than
  this a comma is not a boundary and the cut falls at a word boundary instead
  (PIPE-10), because a reply opening with "Ja," would otherwise be spoken as
  two pieces with a sentence end between them. It changes where a clause is cut
  and not how long a clause may be, so it costs no latency.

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
