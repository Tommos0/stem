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
(`specs/conversation.md`, CONV; `specs/recording.md`, REC).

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

## Configuration

- `:call_log_lines` — 500 (VIEW-11), how many events of a call a page keeps.

## Terms

- **Turn** — one thing the user said and the reply it was answered with: the
  final transcript and the assistant's words.
- **Block** — one part of a turn the page shows: its text, its reasoning or its
  events, foldable when it is not the text.
- **Event** — one line of the call's log (LOG-2), as the page shows it.

## Stored data

The view stores nothing of its own: what it reads back is the transcript's
`reasoning` line (`specs/conversation.md`, CONV-13) and the record's events
(REC-6), both already written, so no shape is added to disk here. A transcript
with no reasoning line and a session whose calls left no record are read as
turns without those blocks, and a record with no line saying the call ended — one
written before REC-16, or one of a call that was killed — is read with its last
events in the last turn rather than in a block below it: backward compatible, and
nothing to migrate.

## Out of scope

- Filtering, searching or sorting the blocks, and keeping a fold's state across
  a reload.
- Showing a lab page's call: a lab page is not the conversation
  (`specs/lab.md`, LAB).
- A block for an event a call did not emit: the view shows the log, and nothing
  is reconstructed for a call that left no record.

## Implementation

- `lib/voice_assistant_web/components/call_components.ex` — the conversation's
  blocks, and the switch that opens them (VIEW-1, VIEW-5, VIEW-6, VIEW-9)
- `assets/js/voice.js` — the live conversation's turns, reasoning and events
  (VIEW-2, VIEW-3, VIEW-4, VIEW-7, VIEW-11, VIEW-12)
- `lib/voice_assistant/session.ex` — the turns and reasoning a page reads back,
  and the events of the call a turn was in (VIEW-9, VIEW-10)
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
- `test/voice_assistant/call_test.exs` (VIEW-2) — the model's reasoning reaches
  the page piece by piece while it answers, and the reply is a message of its
  own.
- No test: VIEW-3, VIEW-7, VIEW-12 — the page's own folds, the order they hold
  their entries in and the page's own notices are the browser's, and nothing
  here runs a browser.
