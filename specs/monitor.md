# Watching Elia's topic

Status: Draft

An ask to Elia answers once — the operator's reply to that text (`specs/elia.md`,
ELIA-14) — and the chat it went to keeps working after it: a task that runs for
minutes, an approval it waits on, a sub-task that finishes at four o'clock. The
caller who asked is told that one reply and nothing after it, because the read
that a tool makes stops with the task. So a session watches the chat it asked: a
process of its own reads the topic every couple of minutes, and what the caller
has not heard yet becomes an event in the conversation — a turn of its own when
a call of that session is up and free of speech, and kept on disk for the next
call in the session when no call is. While a chat has said nothing for a while
the watch asks it for an update, through the same operator route an ask posts
to, so what is presented is Elia's own words and not a canned line. A watch is
one per session and follows the session's active topic (ELIA-12): a new topic
replaces it (ELIA-16).

This is what the design calls the caller being kept informed without holding the
turn open (`specs/async-conversation.md`, ASYNC): an asynchronous result arrives
once and is presented once, where an event arrives for as long as the watch runs.

## Requirements

- **MON-1** A session has at most one watch, and it watches the session's active
  topic: the ask that makes a chat the topic starts a watch on it and a watch on
  another chat is stopped and replaced.
- **MON-2** A watch is a process registered by the session's id and supervised
  apart from the calls, so a call's end leaves it running; it keeps a record on
  disk, and the next call of the session resumes a watch a restart
  interrupted, from that record.
- **MON-3** A watch reads the chat it watches every `:elia_monitor_ms`, and
  compares what it reads with what it last read: the chat's messages and its
  status.
- **MON-4** A read is news when it holds an operator message after the ones
  already presented, or a status other than the one last read; one read makes one
  event, naming the chat, the messages it brought and the status.
- **MON-5** The reply an ask answered is not news: the watch's first read takes
  every message that ask presented as presented.
- **MON-6** When no news has been presented for `:elia_heartbeat_ms`, the watch
  posts `:elia_update_question` to the chat it watches, as an ask posts a text
  (ELIA-12), reads the reply, and that reply is news.
- **MON-7** The reply to an update question is read for at most
  `:elia_update_wait_ms`; a chat that has not answered by then is read again at
  the next interval rather than waited on.
- **MON-8** A read that fails or a post that is refused does not stop the watch:
  it is logged and the next interval tries again, and after
  `:elia_monitor_failures` failures in a row the watch stops, an event saying so.
- **MON-9** An event is written to the session's transcript as a line of the kind
  `event`, naming its source — `news` or `update` — the chat it is about, and the
  text the model is handed (CONV-2).
- **MON-10** An event that arrives while a call of the session is up is handed to
  that call as a pending event, and the call presents it as it presents a
  background result (ASYNC-6, ASYNC-7, ASYNC-8): when and with what else is
  decided by the orchestrator (`specs/orchestrator.md`, ORC-5, ORC-6), and when
  its decision fails, the oldest event is presented in a turn of its own (ORC-9).
- **MON-11** An event that arrives with no call of the session up is kept in the
  session's directory, and the next call in that session takes the kept events
  when it starts and presents them as its own.
- **MON-12** An event is presented at most once: a presented event leaves the
  call's pending events and the session's kept ones, and neither a later turn nor
  a later call presents it again.
- **MON-13** An event the call did not present — silence mode on, or the call
  ending first — is put back among the session's kept events when the call ends.
- **MON-14** No turn is started for an event while silence mode is on, and a
  reply being spoken is not stopped for one (ASYNC-9, ASYNC-10).
- **MON-15** The model is handed an event's text with what happened and told to
  tell the user about it, and the turn speaks it in the model's words as any
  turn's reply is spoken.
- **MON-16** A watch stops when `stop_watching_elia` is called or when
  `:elia_watch_max_ms` has passed since it started, as an event saying which.
- **MON-17** A tool is offered under the name `stop_watching_elia`, declares the
  capability `elia:operate`, is offered to the model only when the call's grant
  covers that capability (TOOL-1), takes no arguments, and answers whether a
  watch was stopped.
- **MON-18** Each event a call presents, and a watch's start, replacement and
  stop, are logged on the call's control channel while a call is up (LOG) and
  written to the session's transcript (CONV-2).

## Terms

- **Watch** — the process that follows one operator chat for one session
  (MON-1), reading it and asking it for updates.
- **News** — what a read found that the caller has not been told (MON-4).
- **Event** — one piece of news, or the reply to an update question, as it enters
  the conversation: a line in the transcript and a turn the call may take
  (MON-9, MON-10).
- **Update question** — the text a watch posts to a chat that has been quiet
  (MON-6), which is what makes the next event Elia's own answer.
- **Kept events** — the events a session holds while no call of it is up
  (MON-11).

## Configuration

- `:elia_monitor_ms` (120 000) — how often a watch reads its chat (MON-3).
- `:elia_heartbeat_ms` (600 000) — how long a chat may say nothing before the
  watch asks it for an update (MON-6).
- `:elia_update_question` — the text that update question posts; a short question
  for the state of the work is the default.
- `:elia_update_wait_ms` (30 000) — how long the reply to it is waited for
  (MON-7).
- `:elia_monitor_failures` (5) — failed reads or refused posts in a row before the
  watch stops (MON-8).
- `:elia_watch_max_ms` (7 200 000) — how long a watch runs before it stops itself
  (MON-16).
- `:elia_url`, `:elia_token`, `:elia_poll_ms` — the same settings an ask uses
  (`specs/elia.md`, ELIA-5): a watch reads and posts through the same route.

## Stored data

Two shapes are new, both in the session's directory beside its transcript
(`specs/session.md`, SESS-9) and beside the topic file (ELIA-13):

- the watch record — the chat it watches, how many of that chat's messages were
  presented, the status last read, when it started, when it last asked for an
  update and how many reads in a row have failed — which is what a restart
  resumes the watch from (MON-2, MON-5);
- the kept events, one NDJSON line each, oldest first, carrying an id, the time,
  the source, the chat and the text, which is what a call with no watch running
  takes when it starts (MON-11, MON-12).

Both are absent for every session that had no watch, and a codebase that predates
them wrote neither: an absent file is read as no watch and as nothing kept, so
the shape is backward compatible and needs no migration. A file that does not
decode is read the same way — no watch, and the lines it holds skipped — rather
than failing the call that reads it, and a transcript line of the kind `event` is
skipped by a reader that does not know it.

## Out of scope

- A push from Elia, SSE included: a watch reads and posts through the operator
  route, and the only thing that decides when something is presented is the call.
- Watching more than one chat per session, or a chat that is not the session's
  active topic: the topic is the conversation the caller is having (ELIA-12).
- Presenting an event while the call is busy: not over the user, not over a reply
  in flight (ASYNC-6, ASYNC-14).
- The rest of phase 6 of the design — deferring an event across opportunities,
  or speaking with nothing pending: which pending events are presented now is
  one orchestrator decision per opportunity (`specs/orchestrator.md`, ORC).
- An event the caller has missed being replayed beyond the next call in its
  session: what is kept is presented by the next call, and after that it is the
  transcript's.
- A badge, count or timeline of watches on the page beyond the log lines
  (MON-18).
- Following an operator chat from outside a session — a lab page's call belongs
  to no session and watches nothing (REC-1).
- Elia asking the caller a question through the call: an approval it waits on is
  an event like any other, and the caller answers it by asking again.

## Implementation

- `lib/voice_assistant/watch.ex` — the watch: what it reads, what it asks, what
  it makes of both, and when it stops (MON-1, MON-3 to MON-9, MON-16)
- `lib/voice_assistant/watch/supervisor.ex` — the registry and supervisor a watch
  is started under, apart from the calls (MON-2)
- `lib/voice_assistant/session.ex` — the watch record and the kept events on disk
  (MON-2, MON-11, MON-12)
- `lib/voice_assistant/call.ex` — the pending events, the turn one is presented
  in, the put-back at the end, and the log lines (MON-10, MON-12 to MON-14,
  MON-18)
- `lib/voice_assistant/pipeline.ex` — the text an event is presented with
  (MON-15)
- `lib/voice_assistant/tools/elia/watch.ex` — `stop_watching_elia` (MON-17)
- `lib/voice_assistant/tools/elia.ex` — the operator client a watch posts and
  reads with (MON-3, MON-6)
- `lib/voice_assistant/application.ex` — the watch registry and supervisor in the
  tree (MON-2)

## Tests

- `test/voice_assistant/monitor_test.exs` (MON-1 to MON-18) — a watch is one per
  session and follows the topic, and a watch a restart interrupted is resumed by
  the next call of its session; a read that brings a message the caller was not
  told is an event; the reply an ask answered is not one; a quiet chat is asked
  for an update and its answer is the event; a failed read does not stop a watch
  and enough of them do; an event is written to the transcript, handed to a call
  that is up and presented in a turn of its own when the call is free and not
  silent; an event that arrived with no call is kept and presented by the next
  one; an event is presented once and one the call did not present is kept
  again; a watch past its deadline stops with an event; and `stop_watching_elia`
  stops it — against an in-process `Plug` in Elia's place, so no test reaches the
  network (HARNESS). An event is presented there by the orchestrator's fallback
  (ORC-9), the fake model answering no decision.
- `test/voice_assistant/orchestrator_test.exs` (MON-10) — the clause MON-10
  gained: events presented as the orchestrator's decision says — two in one
  turn, oldest first, or none yet — and the oldest event in a turn of its own
  when the decision fails.
- `test/voice_assistant/session_test.exs` and
  `test/voice_assistant/tools/elia_test.exs` — the facts the watch leans on: the
  transcript carries the kind `watch` beside `final` (MON-9, MON-18), and an ask
  that answers starts the watch on its topic, which is one read more than the ask
  made (MON-1, MON-5).
