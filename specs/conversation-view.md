# Conversation view

Status: Draft

A call page shows the conversation as one block of text and the log as a pane of
raw lines under it, and a session's page shows what the session said earlier as
the same flat list. So what a call did is only visible while it runs, and as a
stream of lines that belong to no turn: the reasoning the model wrote before it
answered, the tools the turn asked for, what the detector and the two vendors
cost it. This is that conversation as it is read: a turn at a time, with the
detail folded away under the turn it belongs to — the model's reasoning when it
gave any, and the events of the call while that turn was the turn — shown the
same way while the call runs and after it, read back from what the session kept
(`specs/conversation.md`, CONV; `specs/recording.md`, REC). A turn's requests
are part of that detail: what the model was asked with — every message of its
context, the tool results and the system prompt included — is an LLM call's
whole input, and without it a reply that looks wrong cannot be checked against
what produced it (VIEW-13 to VIEW-17).

## Requirements

- **VIEW-1** A page's conversation is a block per turn, in the order the turns
  happened: the user's turn and the reply it was answered with.
- **VIEW-2** The reply's block carries a reasoning block holding the model's
  reasoning for that turn as it arrives, when the model gives any, and no
  reasoning block when it gives none.
- **VIEW-3** The reply's block carries an events block holding the events of the
  call since the turn before it, each with the time it happened, its source, its
  kind, its text and the figures it carries (LOG-2, LOG-8, LOG-9).
- **VIEW-4** The events of a call from its start to its first turn, and from its
  last turn to its end, are the call's own block, above and below the turns — the
  end being the line the record writes when the call ends (`specs/recording.md`,
  REC-16).
- **VIEW-5** A block is folded away until it is opened: it says what it holds —
  what it is and how many entries or characters — and opens and closes on a
  click.
- **VIEW-6** The conversation carries one switch that opens every folded block
  at once and closes them again.
- **VIEW-7** A block holds its entries in the order they happened, newest last,
  and shows its newest entry when it opens.
- **VIEW-8** What was said is shown as it was said, and no line of a block is
  mixed into a turn's text (LOG-7).
- **VIEW-9** A page opened on a session shows the turns the session's transcript
  holds, with each turn's reasoning and the events of the call that turn was in
  read from that call's record (REC-6), and a call started there adds its turns
  to them.
- **VIEW-10** A turn read back carries the events of its call that lie between
  the final it was asked with and the final after it, and a session whose calls
  left no record is shown without events blocks.
- **VIEW-11** A page keeps at most `:call_log_lines` events for a call and drops
  the oldest, so a long call's page does not grow without bound (LOG-6).
- **VIEW-12** A notice of the page's own — a microphone it could not open, a
  socket that closed — is shown as the page's, in the call's block, and never as
  an event of a turn.

- **VIEW-13** A turn's block carries a requests block holding every request the
  call's model was asked with while that turn was the turn
  (`specs/pipeline.md`, PIPE-9), in the order they were made, and a turn it was
  asked nothing in carries no requests block.
- **VIEW-14** A request shows what the model was asked with: every message it
  carried, in the order it carried them, with the role of each and what it
  carried — its content, or the tool calls it named or answered — and the
  provider, the model and the tools the request offered it
  (`specs/recording.md`, REC-17).
- **VIEW-15** A request's messages are folded away until the request is opened,
  behind a button that says what it holds, and the page's one switch opens them
  with the rest (VIEW-6).
- **VIEW-16** A request reaches a live page as it is made, before the answer it
  asks for, as a control message of its own (XPORT-4), and a page keeps at most
  `:call_log_lines` of them, dropping the oldest (VIEW-11).
- **VIEW-17** The requests a call made outside a turn — an orchestrator request
  (`specs/orchestrator.md`, ORC-12) — are the requests block of the call's own
  block the request happened in (VIEW-4).

## Configuration

- `:call_log_lines` — 500 (VIEW-11), how many events of a call a page keeps.

## Terms

- **Turn** — one thing the user said and the reply it was answered with: the
  final transcript and the assistant's words.
- **Block** — one part of a turn the page shows: its text, its reasoning or its
  events, foldable when it is not the text.
- **Event** — one line of the call's log (LOG-2), as the page shows it.
- **Request** — one thing the call's model was asked with: the messages it
  carried, and the provider, the model and the tools it offered.

## Stored data

The view stores nothing of its own: what it reads back is the transcript's
`reasoning` line (`specs/conversation.md`, CONV-13) and the record's events
(REC-6), both already written, so no shape is added to disk here. A transcript
with no reasoning line and a session whose calls left no record are read as
turns without those blocks, and a record with no line saying the call ended — one
written before REC-16, or one of a call that was killed — is read with its last
events in the last turn rather than in a block below it: backward compatible, and
nothing to migrate.

A request is read back from the record's own line (REC-9, REC-17): the messages
it carried, with the provider, the model and the tools beside them. A line
written before REC-17 holds a turn's messages and none of those three, and its
request is shown without them; the orchestrator's request of a record written
before this view shows a request with no messages, which is what that record
kept. Both are read as a request with the detail it has: backward compatible,
and nothing to migrate.

## Out of scope

- Filtering, searching or sorting the blocks, and keeping a fold's state across
  a reload.
- Showing a lab page's call: a lab page is not the conversation
  (`specs/lab.md`, LAB).
- A block for an event a call did not emit: the view shows the log, and nothing
  is reconstructed for a call that left no record.
- A request in a vendor's own wire format, and its raw HTTP body: a request is
  shown as the messages the stage handed the model.

## Implementation

- `lib/voice_assistant_web/components/call_components.ex` — the conversation's
  blocks, and the switch that opens them (VIEW-1, VIEW-5, VIEW-6, VIEW-9)
- `assets/js/voice.js` — the live conversation's turns, reasoning and events
  (VIEW-2, VIEW-3, VIEW-4, VIEW-7, VIEW-11, VIEW-12)
- `lib/voice_assistant/session.ex` — the turns and reasoning a page reads back,
  and the events of the call a turn was in (VIEW-9, VIEW-10)
- `lib/voice_assistant/conversation.ex` — the requests a turn was asked with, and
  the call's own, read back from its record (VIEW-13, VIEW-17)
- `lib/voice_assistant_web/components/call_components.ex` — the requests block,
  a request and the messages it carried (VIEW-13, VIEW-14, VIEW-15, VIEW-17)
- `lib/voice_assistant/call.ex` — the request a call hands the page and its
  record (VIEW-16)
- `lib/voice_assistant_web/socket_events.ex` — a request as the control message
  a page is sent (VIEW-16)
- `lib/voice_assistant_web/controllers/page_controller.ex` — the conversation a
  page is rendered with (VIEW-9)

## Tests

- `test/voice_assistant_web/controllers/page_controller_test.exs` (VIEW-1, VIEW-4, VIEW-5, VIEW-6, VIEW-8, VIEW-11) — a page renders a block per turn,
  the call's own block above and below the turns, a folded block that says what
  it holds and a switch that opens them all, and the reply's text with no line
  of a block in it; the number of lines the page keeps is the configured one,
  handed to the client rather than written into it.
- `test/voice_assistant_web/controllers/page_controller_test.exs` (VIEW-9, VIEW-10) — a session's page renders the turns its transcript holds with their
  reasoning and the events of their call read from its record, and a session
  whose calls left no record renders without events blocks.
- `test/voice_assistant_web/call_socket_test.exs` (VIEW-2) — a piece of the
  model's reasoning reaches the page as its own control message, with the text
  it carries.
- `test/voice_assistant_web/controllers/page_controller_test.exs` (VIEW-13, VIEW-14, VIEW-15, VIEW-17) — a session's page renders a turn's requests as a
  block folded away, each with the messages it carried in their order and with
  their roles, and the provider, the model and the tools it offered; and the
  request a call made outside a turn is in the call's own block.
- `test/voice_assistant_web/call_socket_test.exs` (VIEW-16) — a request reaches
  the client as a text frame of its own, carrying the messages it carried and
  the model it asked.
- `test/voice_assistant/call_test.exs` (VIEW-16) — the call hands the page each
  request it makes, before the answer that request is asked for.
- `test/voice_assistant/call_test.exs` (VIEW-2) — the model's reasoning reaches
  the page piece by piece while it answers, and the reply is a message of its
  own.
- No test: VIEW-3, VIEW-7, VIEW-12 — the page's own folds, the order they hold
  their entries in and the page's own notices are the browser's, and nothing
  here runs a browser.

- No test: the limit of VIEW-16 — dropping the oldest request a page holds — is
  the browser's, and nothing here runs a browser.
