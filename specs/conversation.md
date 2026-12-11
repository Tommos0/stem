# Session transcript

Status: Draft

What a call said, and what was done on its behalf, is a file. One per session,
one line per event, appended as the event happens and never rewritten — because
a call is a stream, and the interesting things in it (a partial, a tool call, a
stage that took 900 ms) are events rather than messages. It is deliberately not
Ecto and not a database: this is one user's assistant on their own machine, and
a file is readable with `tail`, greppable, and cannot be corrupted into
something unopenable by a crash. The model's context is built from this log, and
only from the parts of it the model should see: finals, replies and tool events,
never partial hypotheses, which are guesses that were replaced. It is also what
continues a session: the transcript of the calls before this one is the context
this one is asked with (`specs/session.md`, SESS-10), so the file holds many
calls and each line says which one it belongs to.

## Requirements

- **CONV-1** A session's transcript is one append-only NDJSON file per session,
  under a data directory outside the repository.
- **CONV-2** Event kinds are: call start, call end, state change, utterance
  start, utterance end, partial, final, reply clause, reasoning (CONV-13), tool
  call, tool result, error and timing, and — for a call with background tasks or
  silence mode — task and silence (`specs/async-conversation.md`, ASYNC-15), and
  — for a session with a watch — event (`specs/monitor.md`, MON-9).
- **CONV-3** A line is written when its event happens, and nothing rewrites the
  file.
- **CONV-4** The model's context is built from finals, reply clauses and tool
  events, and never from partials.
- **CONV-5** The context is trimmed to a configured size oldest-first, and a
  turn that falls out of it is summarised into the system context rather than
  dropped silently.
- ~~**CONV-6** Audio is not stored.~~ Retired: the audio a call is given and the
  audio it produces are kept beside the transcript for later analysis
  (`specs/recording.md`, REC).
- **CONV-7** A session's transcript can be read back and used as the context of
  a new call in it.
- **CONV-8** A line carries the wall-clock time its event happened, and, for an
  event of a call, the monotonic time since that call started.
- **CONV-9** A line names the call it belongs to.
- **CONV-10** A session's transcript is read to give the session its name and
  its last-used time, and no index of sessions is kept beside them
  (`specs/session.md`, SESS-14).

- **CONV-11** A message the user typed is written as a final carrying that text,
  with `input` as `typed`; a final with no `input` is one that was spoken.
- **CONV-12** A background result is written as a final carrying its text with
  `input` as `task`, and a final written before this change has no `input`
  field, so the shape is backward compatible and needs no migration.

- **CONV-13** The model's reasoning for a turn is written as one line of kind
  `reasoning` carrying the text it gave, once the reasoning for that turn is
  over — when the reply's first text arrives, a tool is asked for, or the turn
  ends — so the session keeps what the model thought before it answered, and the
  model's context is not built from it (CONV-4).

## Configuration

- `:data_dir` — default `~/.local/share/voice_assistant`, holding a directory
  per session (CONV-1, `specs/session.md`, SESS-9)
- `:context_limit_turns` — CONV-5

## Stored data

The NDJSON shape is new, and it is one file per session rather than one per
call: no code wrote the per-call shape, so there is nothing older to read and
nothing to migrate. Any change to an event's fields is backward compatible only
if the reader tolerates an absent field — otherwise it needs a read-time
fallback, and the change says which it is here. A typed message's final line
carries `input` (CONV-11) and a final written before it does not: a line
without the field is a spoken turn, so the shape is backward compatible and
needs no migration. A line of kind `reasoning` (CONV-13) is skipped by a reader
that does not know it and is never part of the model's context, so this too is
backward compatible and needs no migration. A background task's result is a final whose `input` is
`task` (CONV-12, ASYNC-5), with the tool's `name` and its `outcome` beside the
text, and a task's start and a change of silence mode are lines of the kinds
`task` and `silence`: a reader that predates them reads the final as a turn and
skips the two kinds, and an `event` line (MON-9) is skipped by a reader that
does not know it, so this too is backward compatible and needs no
migration.

## Out of scope

- Audio in the transcript: the transcript is text, and a call's audio is the
  record's (`specs/recording.md`, REC).
- A database, an index, or full-text search over past sessions.
- Writing a transcript for a call that never got past authentication, or for a
  lab page's call, which belongs to no session (`specs/recording.md`, REC-1).

## Implementation

- `lib/voice_assistant/session.ex` — the transcript's file, and reading it back
  as a context (CONV-1, CONV-3, CONV-7, CONV-10)
- `lib/voice_assistant/call.ex` — the events a call writes (CONV-2, CONV-8,
  CONV-9, CONV-11)
- `lib/voice_assistant/pipeline.ex` — the context built from a transcript and
  trimmed to `:context_limit_turns` (CONV-4, CONV-5)

## Tests

- `test/voice_assistant/session_test.exs` (CONV-1, CONV-2, CONV-3, CONV-8, CONV-9, CONV-10) — a session's transcript is a file of NDJSON lines, appended as their events happen; a line carries both times, its call and its kind; a line that was not finished is skipped; and the sessions are listed from the transcripts with nothing indexed beside them.
- `test/voice_assistant/call_test.exs` (CONV-2, CONV-3, CONV-8, CONV-9,
  CONV-11) — a call's events are written to its session's transcript as they happen, one to a line, and nothing rewrites what is there; and a message the user typed is a final that says it was typed.
- `test/voice_assistant/pipeline_test.exs` (CONV-4, CONV-5, CONV-7) — the context is a session's turns and never a partial; a tool round with no result is left out; the request carries the session's turns and this one; and what falls out of the window is the system message's digest.
- `test/voice_assistant/call_test.exs` (CONV-13) — the model's reasoning for a
  turn is written as one line of kind `reasoning` with its text, once the
  reasoning is over and before the turn's reply lines, and the model's context
  is built without it.
- `test/voice_assistant/async_test.exs` (CONV-12) — a background result is a final whose `input` is `task`, written once, and a final the user spoke still has no `input`.
- `test/voice_assistant/pipeline_test.exs` (CONV-12) — a transcript with a `task` final and finals written before it, with no `input`, reads back as one context.
- `test/voice_assistant/call_test.exs` (CONV-4, CONV-7) — each turn's request carries the prompt, what the session has said and this turn, and a call is asked with what its session said before it.
