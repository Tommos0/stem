# Call recording

Status: Draft

A call is a chain of stages that turn a microphone into a voice, and the
interesting failures are the silent ones: a word the recogniser never heard, a
model that answered from a stale context, a clause cut too short to be worth
speaking. The transcript says what was said and nothing about how it was
arrived at — it holds no audio, no partial hypothesis and no stage timing — so a
call that belongs to a session leaves a record of itself beside it: the audio it
was given and the audio it produced, every event it emitted with the time it
happened and the figures it carried, and each stage's own input and output.
That is what a later look at the call is read from — a wrong transcript checked
against the sound that produced it, a detector that fired on a door, a clause
length or a prompt to revisit — and none of it can be re-derived from the
transcript alone.

A record is written for the analysis and not for the call, and it must not cost
the call anything: the audio path is held to `specs/latency.md` (LAT-1, LAT-2),
so the frames go to a process of the call's own and nothing on the path waits on
a write. It is the call log's principle (LOG-4) one step further: the log is a
line the page shows while the call runs, and the record is the same line, with
the audio beside it, kept for afterwards.

## Requirements

- **REC-1** A call that belongs to a session is recorded; a call that belongs to
  none — a lab page's call — is not (`specs/session.md`, SESS-8;
  `specs/lab.md`, LAB-11).
- **REC-2** A call's record is a directory of its own under its session's, named
  by the call's id (SESS-9).
- **REC-3** The first line of a record names the call, its session, when it
  began, and the stages it runs with the provider, model and voice of each.
- **REC-4** Every frame of inbound audio the call receives is written in the
  order it arrived, and every frame of outbound audio it produces is written as
  it is produced (XPORT-2, XPORT-3).
- **REC-5** The stored audio is raw PCM, 16-bit little-endian mono at the call's
  own sample rate.
- **REC-6** Every event of the call is written as one NDJSON line as it happens,
  with the wall-clock time it happened, the time since the call started, its
  source, its kind, its text and the figures that line carries (LOG-1, LOG-2,
  LOG-8, LOG-9).
- **REC-7** An event about audio says where in the stored audio it is: the range
  of the input a speech-to-text request was given, and the range of the output a
  clause produced.
- **REC-8** Every hypothesis speech to text produced is written, a partial and a
  final alike, and a request is written with the audio it was given (PROV-3).
- **REC-9** The messages the model was asked with are written, and every delta,
  tool call and tool result it answered with, in the order they happened
  (PIPE-9).
- **REC-10** The text given to synthesis is written with the length of the audio
  it produced (PIPE-4).
- **REC-11** Each stage's measured time and the call's time to first audio are
  written with the figures of their event (PIPE-8, LAT-4).
- **REC-12** Nothing on the audio path waits on the record: a frame is handed to
  a process of the call's own, and the call is not blocked by it (LAT-1, LAT-2).
- **REC-13** A record is written as the call happens and is never rewritten; a
  call that ends, or crashes, leaves the lines and the audio it wrote.
- **REC-14** Recording is configuration, and a call whose recording is off
  writes no record.

- **REC-15** The model's reasoning for a turn is written as one line of the
  record, with the text it gave, when the reasoning for that turn is over
  (`specs/conversation.md`, CONV-13).

- **REC-16** A call that ends writes its end as the last line of the record, with
  the reason it ended and how many turns it had, so that a record read back has
  an end as well as a start (`specs/conversation-view.md`, VIEW-4).

- **REC-17** A request's line carries the provider, the model and the tools the
  request offered the model beside the messages it carried, so what a model was
  asked is read back with what answered it (`specs/conversation-view.md`,
  VIEW-14).

## Configuration

- `:data_dir` — the directory a session and its records live under
  (`specs/conversation.md`, CONV-1)
- `:recording` — true, whether a call that belongs to a session is recorded
  (REC-14)

## Terms

- **Record** — what a call leaves on disk for later analysis: the audio it was
  given and the audio it produced, its events with their times and figures, and
  each stage's own input and output. Not the call's transcript
  (`specs/conversation.md`, CONV), which is the conversation's text, and not the
  capture a lab page is sent (`specs/lab.md`, LAB-13), which is a page's.

## Stored data

A record is new, so nothing older is read: it is written and read by this code
only. Its audio is raw PCM with the format of REC-5 and no header, so a listener
needs the call's own sample rate, which the record's first line carries (REC-3);
the lines are NDJSON whose fields are added and never removed, so a reader
tolerates an absent field and a change that removes one needs a read-time
fallback and says so here. A request's line gains the `provider`,
`model` and `tools` figures beside the messages REC-9 writes (REC-17), and a
line written before them carries the messages and none of the three: a reader
tolerates that, so the change is backward compatible and needs no migration. A call that crashed leaves a last line that may be
incomplete and audio with no trailer: a reader stops at the last complete line
and plays the audio it has. A record written before REC-16 has no line saying
the call ended — and neither has one of a call that was killed rather than
stopped — so a reader places a trailing event where it is rather than looking
for an end: backward compatible, and nothing to migrate.

## Out of scope

- Sending a record anywhere, or a service that analyses it: a record is a file
  on this machine.
- Rotation, compression, retention or deletion: a record is kept until the user
  removes it, and the audio is the bulk of it.
- Redacting anything: a record holds what was said, in the clear.
- A record of a lab page's call, which belongs to no session (REC-1).

## Implementation

- `lib/voice_assistant/recording.ex` — the writer: the audio files, the event
  lines and the process the call hands them to (REC-2 to REC-6, REC-12, REC-13)
- `lib/voice_assistant/call.ex` — the frames and events a recorded call hands
  the writer, and the figures they carry (REC-4, REC-7 to REC-11)
- `lib/voice_assistant/session.ex` — the session directory a record is written
  under (REC-1, REC-2)

## Tests

- `test/voice_assistant/recording_test.exs` (REC-2 to REC-7, REC-12, REC-13, REC-14) — a record is a directory under its session's named by the call's id, and an id that is not a name cannot reach outside it; its first line names the call, the session and the stages; the frames are written in the order they went, as the raw PCM they were; an event is one line with its times, its source, its kind, its text and its figures; an event about audio carries the range it is about; a figure that cannot be encoded is written as the text it inspects to; a frame is handed over and not waited on; a call that dies closes its record; and a call whose recording is off writes none.
- `test/voice_assistant/call_test.exs` (REC-15, REC-16) — the model's reasoning
  is one line of the record, with the text it gave, and a call that ends writes
  its end as the record's last line, with the reason it ended.
- `test/voice_assistant/call_test.exs` (REC-1, REC-2, REC-4, REC-5, REC-7, REC-8, REC-9, REC-10, REC-11, REC-13, REC-17) — a call that belongs to a session is recorded, its input and its output as the frames they were; the record places each request's audio and keeps every hypothesis; the model's request with the provider, the model and the tools it offered, its deltas, the clauses with the audio they produced and each stage's measured time are written; and a call that belongs to no session writes no transcript.
