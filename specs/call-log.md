# Call log

Status: Draft

A call is a state machine over an audio stream, and almost everything it decides
is invisible while it decides it: an onset made by one frame's level, a stage
opened, a request sent to a vendor, a hypothesis that came back empty. When a
call behaves strangely — a transcript arrives that nobody said, a reply is cut
off by a door — there is nothing on the page that says which step decided it,
and a `Logger` line in the server's console is not something the person holding
the microphone is looking at. So a call says what it does while it does it, on
the control channel it already has, and the call page shows those lines as a
running log beside the transcript. This is the instrument for the question the
audio path keeps asking: what did the voice-activity detection actually hear,
and what did it cost a vendor.
A line also says where it came from and carries the figures its event is about
as the numbers they are, so a pane can place a line and group it instead of
reading it (LOG-8, LOG-9).

## Requirements

- **LOG-1** A call emits a log line for each of its pipeline events as it
  happens, in the order they happen: state change, voice-activity onset and end,
  stage open, stage request with the length of audio it carries, hypothesis,
  reply delta, clause cut, tool call, tool result, a clause synthesized with the
  length of audio it produced, a stage repointed to another voice
  (`specs/voice-switch.md`, VOICE-6), stage close, an utterance dropped for
  being too short (`specs/turn-taking.md`, TURN-11), barge-in, error, timing,
  and call end.
- **LOG-2** A log line carries a monotonic time in milliseconds since the call
  started, a kind, and a one-line text.
- **LOG-3** The onset and end lines record the level of the frame that decided
  them.
- **LOG-4** A log line reaches the socket as a control message, and nothing on
  the audio path waits on it (LAT-1, LAT-2).
- **LOG-5** The call page shows the log's lines as they arrive, one line per
  event, newest last (`specs/conversation-view.md`, VIEW-3).
- **LOG-6** The page keeps at most `:call_log_lines` lines and drops the oldest,
  so a long call's page does not grow without bound.
- **LOG-7** What was said holds the conversation and nothing else — the user's
  transcript and the assistant's reply — and a log line is never mixed into it:
  a turn's lines are shown in that turn's own block (`specs/conversation-view.md`,
  VIEW-3).
- **LOG-8** A log line carries the source of the event it records: the
  detector, speech to text, the model, the voice or the call. The raw input is
  not a source a line has: an entry is an event of the call, and the frames the
  detector was fed are drawn from the level samples beside the entries (LAB-23,
  LAB-24).
- **LOG-9** A log line carries the figures of its event as the numbers they
  are — the audio a stage was sent, the audio it produced, a frame's level, and
  the provider, model and voice a stage ran with — and a line whose event has no
  figures carries none.

## Configuration

- `:call_log_lines` — 500 (LOG-6), how many lines the page keeps.

## Terms

- **Log line** — one event of a call, as the page shows it.
- **Level** — a frame's root-mean-square amplitude, from 0.0 for silence to 1.0
  for full scale.
- **Source** — the part of the call an event came from: the input, the
  detector, speech to text, the model, the voice or the call.

## Stored data

Nothing the page holds is stored: a log line lives in the page's memory for as
long as the page does, and the call's transcript holds no line of it
(`specs/conversation.md`, CONV-2). The record of a call that belongs to a
session writes the same events to disk (`specs/recording.md`, REC-6) — that is
the record's business and not the page's — and no shape the page holds outlives
the page.

## Out of scope

- Persisting the log, or a history for a call that has ended.
- Filtering, searching or a level of severity in the page.
- Logging anything but a live call: nothing here is a server log, and the
  harness and the other calls are not shown.

## Tests

- `test/voice_assistant/call_test.exs` (LOG-1, LOG-2, LOG-3, LOG-4) — a line per
  event in the order the events happen, the monotonic time and the kind on each,
  the level on the onset line, and outbound audio that still arrives while the
  lines do.
- `test/voice_assistant/call_test.exs` (LOG-8, LOG-9) — a line carries the
  source of its event, and the figures its event is about as numbers, and a line
  whose event has none carries none.
- `test/voice_assistant/speech/stt_test.exs` (LOG-1) — the stage's request is a
  line carrying the audio it sends, and a stage that is closed has its close.
- `test/voice_assistant_web/call_socket_test.exs` (LOG-2, LOG-4) — a line reaches
  the client as a JSON text frame with its kind, its time and its text.
- `test/voice_assistant_web/controllers/page_controller_test.exs` (LOG-5, LOG-7) —
  the page shows a turn's lines in that turn's own block, and the reply's text
  holds no line of them (`specs/conversation-view.md`, VIEW-3, VIEW-8).
- No test: LOG-6 — keeping the last `:call_log_lines` lines and scrolling to the
  newest is the browser's, and nothing here runs a browser.
