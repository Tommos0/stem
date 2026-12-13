# Asynchronous conversation

Status: Implemented

An assistant that hands work to a slow agent — Elia, which takes minutes for a
task — cannot hold the turn open while the agent works: the caller would hear
nothing, and a turn's deadline would cut the agent off. So a tool can declare
that it does not answer inside the turn. Its call starts a background task that
belongs to the call and not to the turn that started it, the model is told at
once that the task has started, and the conversation goes on. When the task
answers, its result is the call's to present: the runtime, and never the agent,
decides when it is spoken — not over the user, not over a reply in flight, and
not at all while the user has asked for quiet. This is phases 2 and 4 of the
design in `docs/research/ontwerp-asynchrone-gesprekken.md`: asynchronous agent
results, and output under control with silence mode as a hard block on speech
enforced by the call. What was decided along the way, and what the later phases
are, is in `docs/async-open-questions.md`.

A turn taken while silence mode is on still runs: the model is asked, so a
caller who says "be quiet, and ask Elia to deploy" still has Elia asked, and the
reply's text is written to the transcript — but none of its audio is written,
and the turn hands the model no pending result, so a result is never used up on
a turn nobody hears.

## Requirements

- **ASYNC-1** A tool declares whether it answers inside the turn; a tool that
  declares nothing is synchronous.
- **ASYNC-2** An asynchronous tool's call starts a task and answers the model
  that the task has started, and never with its result.
- **ASYNC-3** A background task runs under the call and not under the
  utterance: a barge-in and the end of the turn leave it running, and the
  call's end stops it.
- **ASYNC-4** A task that answers, fails or outlives its deadline leaves a
  pending result on the call, naming the tool and which of the three happened,
  in the order the results arrive.
- **ASYNC-5** A pending result is written to the session's transcript when it
  arrives, as a final carrying its text with `input` as `task`.
- **ASYNC-6** The call starts a turn of its own for a pending result only when
  silence mode is off, no speech is being collected, the detector is not hearing
  speech and no reply is in flight; which result, and whether one is presented
  now, is decided by the orchestrator (`specs/orchestrator.md`, ORC-1, ORC-5,
  ORC-6), and is the oldest when its decision fails (ORC-9); the result is that
  turn's transcript.
- **ASYNC-7** A pending result is handed to the model with the next turn the
  call takes with silence mode off — the one started for it, or the user's
  next, spoken or typed — and leaves the pending results then, so a result is
  presented at most once.
- **ASYNC-8** A turn started for a result is a turn as any other: its reply is
  spoken, written and interruptible, and when it ends the call is listening
  again.
- **ASYNC-9** Silence mode is a state of the call, off when the call starts,
  and no turn is started for a pending result while it is on.
- **ASYNC-10** While silence mode is on the call writes no audio of a reply,
  and a reply being spoken when it turns on stops at once.
- **ASYNC-11** A final transcript holding one of the configured quiet phrases
  turns silence mode on before any audio of the turn's reply is written, and
  one that does not turns it off.
- **ASYNC-12** A message the user typed turns silence mode off as a spoken
  final does, and on when it holds a quiet phrase.
- **ASYNC-13** The `quiet` tool turns silence mode on when the model calls it,
  and its result tells the model that nothing more is spoken until the user
  speaks again.
- **ASYNC-14** A task that outlives `:task_timeout_ms` is stopped and its result
  is a timeout, presented as any other result is.
- **ASYNC-15** Each task's start, its result and each change of silence mode
  are logged on the call's control channel and written to the session's
  transcript.

## Terms

- **Asynchronous tool** — a tool whose `async?/0` answers true: its call does
  not wait for its result inside the turn.
- **Task** — one run of an asynchronous tool, started by the model's call and
  owned by the call process.
- **Pending result** — what a task left behind — its answer, its failure or its
  timeout — waiting to be handed to the model.
- **Silence mode** — the call's state in which no reply audio is written and no
  turn is started for a pending result.
- **Quiet phrase** — a phrase such as "stil" or "be quiet" which, found as whole
  words in what the user said, turns silence mode on.

## Configuration

- `:task_timeout_ms` — under `:tools`, default 300 000: the deadline of a
  background task (ASYNC-14), which replaces `:tool_timeout_ms` for an
  asynchronous tool (TOOL-9).
- `:quiet_phrases` — under `:voice`: the phrases of ASYNC-11 and ASYNC-12,
  Dutch and English, matched case-insensitively on whole words.

## Out of scope

- The rest of phase 6 of the design — deferral, priority and speaking with
  nothing pending: which pending thing is presented and when is one decision of
  the call's model per opportunity (`specs/orchestrator.md`, ORC), and the model
  words what it is handed.
- An agent asking the user a question through the call (phase 3).
- Topics, a conversation stack, an interaction queue and a task registry the
  model can read (phase 5).
- Priority between simultaneous results beyond what one orchestrator decision
  gives (ORC-5): its fallback presents them oldest first (ORC-9).
- Telling a result that is no longer relevant from one that is: every result is
  presented once.
- Lifting silence mode by anything other than the user's own next turn, and any
  kind of quiet beyond on and off (`listening_only`, `do_not_disturb`).
- Stopping or querying a task that is running: a task runs to its result or its
  deadline.

## Stored data

A result is written to the session's transcript as a `final` line with `input`
as `task`, the tool's name and the outcome beside the text (CONV-12), and a task
start and a change of silence mode are lines of the kinds `task` and `silence`.
A reader that predates them reads a `task` final as a turn and skips the other
two kinds, and a transcript written before this change has none of them: the
shape is backward compatible and needs no migration.

## Implementation

- `lib/voice_assistant/tools.ex` — the optional `async?/0` callback and the
  task deadline (ASYNC-1, ASYNC-14)
- `lib/voice_assistant/utterance.ex` — an asynchronous tool's call answered at
  once and handed to the call; `quiet/1`, which drops a reply's audio and stops
  its synthesis (ASYNC-2, ASYNC-10)
- `lib/voice_assistant/call.ex` — the tasks under the call's supervisor, the
  pending results, the output policy, silence mode and the audio gate
  (ASYNC-3 to ASYNC-15)
- `lib/voice_assistant/pipeline.ex` — the results a turn's request carries, the
  text a result is presented with, and a `task` final read back as context
  (ASYNC-7, CONV-12)
- `lib/voice_assistant/tools/quiet.ex` — the `quiet` tool (ASYNC-13)
- `lib/voice_assistant/tools/elia.ex` — `ask_elia`, the first asynchronous tool

## Tests

- `test/voice_assistant/async_test.exs` (ASYNC-1, ASYNC-2, ASYNC-3, ASYNC-4,
  ASYNC-5, ASYNC-6, ASYNC-7, ASYNC-8, ASYNC-9, ASYNC-10, ASYNC-11, ASYNC-12,
  ASYNC-13, ASYNC-14, ASYNC-15) — a tool that declares itself asynchronous
  answers the model at once and its result arrives later; a barge-in and the end
  of the turn leave the task running and the call's end stops it; a result is
  recorded, written once as a `task` final and presented in a turn of its own
  only when the call is free and not silent; the result reaches the model's
  request with the turn started for it and with the user's next turn; a result's
  turn is interrupted as any turn is; a quiet phrase and the `quiet` tool silence
  the call, a typed message lifts it; a task past its deadline is stopped and
  presented as a timeout; and the log and transcript lines of a task and of
  silence mode. Which result is said, and when, is the orchestrator's: the fake
  model here answers no decision, so what these tests see is its fallback, the
  oldest result in a turn of its own (ORC-9).
- `test/voice_assistant/orchestrator_test.exs` (ASYNC-6) — the clause ASYNC-6
  gained: the result presented, or left pending, as the orchestrator's decision
  says, the oldest when the decision fails, and only when the call is free.
- `test/voice_assistant/pipeline_test.exs` (ASYNC-7) — a turn's request carries
  the results it was handed in front of its transcript, and a `task` final in a
  transcript is read back as what the model was handed.
