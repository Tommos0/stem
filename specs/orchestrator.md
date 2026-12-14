# One orchestrator decides what is presented

Status: Implemented

The call decides on its own when a background result or an event of the
session's watch is spoken (`specs/async-conversation.md`, ASYNC;
`specs/monitor.md`, MON): when it is free, it starts a turn for the oldest
pending thing, every one of them in a turn of its own, and no model is asked
anything about it. That is fixed code where the design asks for a decision —
phase 1 of `docs/research/ontwerp-asynchrone-gesprekken.md`, one central model
that receives the question, decides whether the agent is needed, and processes
its result. The first two parts are the call's model already (`specs/pipeline.md`,
`specs/tools.md`); this spec adds the third. When the call is free and something
is pending, the call asks its model one short request — what is pending, and
what the call's situation is — and the answer decides what is said now: one of
the pending things, several of them as one turn, or nothing yet. The runtime
stays the owner of the interaction: the model decides, and the call executes the
decision and nothing more. It starts the turn, the turn says what it would have
said today, and whether the call is free, silence mode and the audio gate stay
the call's own (ASYNC-9, ASYNC-10). A decision that does not come, or cannot be
read, falls back to the fixed policy, so a broken orchestrator never loses a
result.

## Requirements

- **ORC-1** When the call is free — silence mode off, no speech being collected,
  the detector not hearing speech and no reply in flight — and at least one
  background result or watch event is pending, the call makes one orchestrator
  request to the call's model.
- **ORC-2** An orchestrator request is made once per opportunity: when the call
  becomes free with something pending, or when something becomes pending while
  the call is free and no orchestrator request is outstanding; at most one is
  outstanding at a time, and a decision of nothing yet makes no further request
  until the next opportunity.
- **ORC-3** An orchestrator request carries a snapshot: the oldest pending things
  up to `:orchestrator_max_items`, each with an id, its kind (`result` or
  `event`), the tool or source it came from, how long it has been pending and
  its text cut to `:orchestrator_text_chars` characters; how many more are
  pending beyond those; how long since the user last spoke; and the text of the
  last user turn and of the last reply, each cut to `:orchestrator_text_chars`.
- **ORC-4** An orchestrator request is the configured `:orchestrator_prompt` and
  the snapshot, offers the model no tools, and asks for a decision naming the ids
  of the pending things to present now — none, one or several — and a reason.
- **ORC-5** A decision naming one or more pending things starts one turn whose
  transcript is the text each of them is presented with (ASYNC-7, MON-15), in the
  order they became pending; each leaves the pending results or events as a
  presented one does (ASYNC-7, MON-12).
- **ORC-6** A decision naming none starts no turn and leaves every pending thing
  pending, to be presented at a later opportunity or handed to the user's next
  turn (ASYNC-7).
- **ORC-7** A decision is executed only if the call is still free when it
  arrives; an orchestrator request outstanding when the call stops being free is
  cancelled, and a decision that arrives after that is discarded.
- **ORC-8** An id in a decision that is no longer pending is skipped, and the
  rest of the decision is executed.
- **ORC-9** A decision that has not arrived after `:orchestrator_timeout_ms`, an
  answer that is not a decision or names an id the snapshot did not hold, and an
  orchestrator request that fails, fall back to the fixed policy: the oldest
  watch event, or when there is none the oldest pending result, is presented in
  a turn of its own.
- **ORC-10** A turn started from a decision or its fallback is a turn as any
  other: its reply is spoken, written to the transcript and interruptible, and
  when it ends the call is listening again (ASYNC-8).
- **ORC-11** An orchestrator request writes no line to the session's transcript,
  produces no audio, and is not a reply in flight: the user's speech or typed
  message starts the user's turn at once and never waits on it.
- **ORC-12** Each orchestrator request is logged on the call's control channel
  and written to the call's record with the messages it was asked with — the
  prompt and the snapshot — and its answer with the decision, the reason it
  gave, the time it took, and — when the fixed policy was used — which of
  timeout, malformed answer or failure caused it (LOG-1, REC-6, REC-17,
  `specs/conversation-view.md` VIEW-17).

## Terms

- **Pending thing** — a background result (ASYNC-4) or a watch event (MON-10)
  the call has not presented yet.
- **Opportunity** — the moment ORC-2 names: the call becoming free with
  something pending, or something becoming pending while the call is free.
- **Orchestrator request** — the one request to the call's model an opportunity
  makes (ORC-1, ORC-4); it is not a turn.
- **Snapshot** — what an orchestrator request carries: the pending things and
  the call's situation, bounded (ORC-3).
- **Decision** — the model's answer to an orchestrator request: the ids to
  present now, possibly none, and a reason.
- **Fixed policy** — the output policy before this spec: the oldest watch event,
  else the oldest pending result, in a turn of its own (ORC-9).

## Configuration

Under `:voice`, beside `:quiet_phrases`:

- `:orchestrator_timeout_ms` (4 000) — how long a decision is waited for before
  the fixed policy presents (ORC-9). The request is not on the path from the
  user's speech to the first audio (LAT-1), so this bounds how late a result is
  spoken, not how fast a reply is.
- `:orchestrator_max_items` (5) — how many pending things one snapshot carries
  (ORC-3).
- `:orchestrator_text_chars` (400) — how much of each text a snapshot carries
  (ORC-3).
- `:orchestrator_prompt` — what the model is told it decides: that it is
  choosing what a voice assistant tells its user now, of the pending things
  listed, that several may be told together when they belong together, that
  nothing yet is a valid answer, and the JSON shape of the answer
  (`{"present": [ids], "reason": "..."}`).

The model is the call's own: the LLM stage's provider and model, as a lab page
or configuration points it (PROV-6).

## Out of scope

- Phase 3 of the design: an agent asking the user a question through the call,
  and a pending question the model routes the user's answer to.
- Phase 5: topics, a conversation stack, an interaction queue and a task
  registry the model can read, and more than one agent.
- The rest of phase 6: recognising and resuming topics, priority between
  simultaneous results beyond what one decision gives, deferring a result across
  several opportunities or to a time of the model's choosing, and the model
  deciding on its own to speak with nothing pending.
- The model rewording, summarising or dropping a pending thing: the decision
  chooses which and when, and a presented thing is presented with the text it
  has today. A thing the model never chooses waits for the user's next turn.
- Deciding anything while the call is not free: whether the call is free,
  silence mode and the audio gate stay the call's (ASYNC-9, ASYNC-10), and no
  decision lifts silence or speaks over the user.
- A separate model, vendor or key for the orchestrator.
- Showing the decision on the page beyond the log lines.

## Stored data

The session's transcript gains nothing: an orchestrator request writes no line
(ORC-11), and a turn it starts writes the lines a presented result or event
writes today — the `task` final and the `event` line join the turn's lines, as a
user's turn already takes several pending results at once (ASYNC-7). A turn
holding several of them reads back as one turn with several, which
`Pipeline.history/1` already reads. The call's record gains lines of a new kind
for the request and the decision (ORC-12); a record is read back by the
conversation view (`VoiceAssistant.Conversation`, VIEW-4), which decodes a line
of any kind and shows it as an event under its turn, and a record written before
this change has none. Both shapes are backward compatible and need no migration.

## Implementation

- `lib/voice_assistant/call.ex` — the opportunity, the outstanding request and
  its cancellation, executing a decision and the fallback, which replace
  `maybe_present/1`'s fixed choice; `free?/1` and `take_results/1` unchanged
  (ORC-1, ORC-2, ORC-5 to ORC-12)
- `lib/voice_assistant/orchestrator.ex` — new: the snapshot, the request's
  messages and the reading of an answer into a decision or a malformed one
  (ORC-3, ORC-4, ORC-9)
- `lib/voice_assistant/pipeline.ex` — the text a result and an event are
  presented with, joined for a turn of several (ORC-5)
- `config/config.exs` — the four settings above

## Tests

- `test/voice_assistant/orchestrator_test.exs` (ORC-1, ORC-2, ORC-3, ORC-4,
  ORC-5, ORC-6, ORC-7, ORC-8, ORC-9, ORC-10, ORC-11, ORC-12) — the snapshot's
  item and text bounds, the count beyond them and the call's situation; the
  request as the configured prompt and the snapshot, with no tools offered; an
  answer read as a decision only when it names ids the snapshot held, a fence
  around it tolerated; a decision's ids still pending chosen in the order they
  became pending, the rest skipped; the fixed policy as the oldest event, else
  the oldest result. Against the fake model answering with decisions checked in
  under `test/fixtures/orchestrator/` (HARNESS): one request per opportunity
  and none while a reply is in flight; a decision of none starting no turn and
  asking nothing more, its result handed to the user's next turn; a decision of
  two events told in one turn, oldest first, and one of a result; a request
  cancelled, its process gone and its answer never executed when the user types
  or speaks, the typed turn not waiting on it; a timeout, a malformed answer, an
  unknown id and a failed request each falling back to the oldest event; a turn
  from a decision spoken, written and interrupted; no transcript line and no
  turn for a request; and the log and record lines of a request, its decision
  and a fallback with its cause.
- `test/voice_assistant/async_test.exs` (ORC-9) — with no decision the fake
  model can give, a pending result is presented by the fallback once the call is
  free.
- `test/voice_assistant/monitor_test.exs` (ORC-9) — the same for a watch event.
