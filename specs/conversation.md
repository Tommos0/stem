# Call transcript

Status: Draft

What a call said, and what was done on its behalf, is a file. One per call, one
line per event, appended as the event happens and never rewritten — because a
call is a stream, and the interesting things in it (a partial, a tool call, a
stage that took 900 ms) are events rather than messages. It is deliberately not
Ecto and not a database: this is one user's assistant on their own machine, and
a file is readable with `tail`, greppable, and cannot be corrupted into
something unopenable by a crash. The model's context is built from this log, and
only from the parts of it the model should see: finals, replies and tool events,
never partial hypotheses, which are guesses that were replaced.

## Requirements

- **CONV-1** A call's transcript is one append-only NDJSON file per call, under
  a data directory outside the repository.
- **CONV-2** Event kinds are: call start, call end, state change, utterance
  start, utterance end, partial, final, reply clause, tool call, tool result,
  error and timing.
- **CONV-3** A line is written when its event happens, and nothing rewrites the
  file.
- **CONV-4** The model's context is built from finals, reply clauses and tool
  events, and never from partials.
- **CONV-5** The context is trimmed to a configured size oldest-first, and a
  turn that falls out of it is summarised into the system context rather than
  dropped silently.
- **CONV-6** Audio is not stored.
- **CONV-7** A call log can be read back and used as the context of a new call.

## Configuration

- `:data_dir` — default `~/.local/share/voice_assistant/calls`
- `:context_limit_turns` — CONV-5

## Stored data

The NDJSON shape is new, so nothing older is read: a log is written and read by
this code only. Any change to an event's fields is backward compatible only if
the reader tolerates an absent field — otherwise it needs a read-time fallback,
and the change says which it is here.

## Out of scope

- Storing audio, with or without encryption.
- A database, an index, or full-text search over past calls.
- Writing a log for a call that never got past authentication.

## Tests

- No test: CONV-1 to CONV-7 — no code yet; the log is phase 7
  (`specs/plans/build-order.md`).
