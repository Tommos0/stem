# Transport

Status: Draft

One WebSocket per call carries the audio in both directions and a small JSON
control channel beside it. The alternative was WebRTC, which brings Opus, a
jitter buffer and transport-level echo cancellation — and also an SFU-shaped
problem in Elixir, an ICE negotiation to debug and a second stack to learn,
before a single word has been transcribed. For one local user in one browser
tab on the same machine, uncompressed audio is cheap and the browser's own
`echoCancellation` constraint does the job WebRTC's would have done. So v1 is
the simpler thing: `getUserMedia` with echo cancellation, WebAudio resampling to
16 kHz mono, and a socket. Binary frames are audio and nothing else; everything
else is a JSON text frame, so a frame's kind is its opcode and never a field
someone forgot to set.

The outbound direction has one more thing to get right, and it is not latency:
the frames of a reply have to be written at the rate a speaker plays them, with
a little lead in hand (`XPORT-9`, `XPORT-10`). A stream written a few percent
slowly is one the page can only keep up with by putting a gap in it, and a voice
with a gap every few frames is heard as a crackle rather than as a loss.

## Requirements

- **XPORT-1** A call is one WebSocket, opened with the user's browser session
  and the call id.
- **XPORT-2** Inbound audio is binary frames of PCM 16-bit little-endian mono at
  16 kHz, each at most 100 ms of audio.
- **XPORT-3** Outbound audio is binary frames in the same format.
- **XPORT-4** Control messages are JSON text frames: a `start` naming the
  session it continues, or none to begin one, the call and, on a lab page, the
  vendor and model chosen for each stage it runs (`specs/lab.md`, LAB-7); a
  `text` carrying a message the user typed (XPORT-16); and outbound, a
  `started` naming the call and the session it belongs to, state,
  partial transcript, final transcript, reply text, the model's reasoning
  (XPORT-19), tool event, a request with the messages it carried
  (`specs/conversation-view.md`, VIEW-16), error and a call log line
  (`specs/call-log.md`, LOG-2).
- **XPORT-5** A frame addressed to a call other than the socket's own is refused
  and the socket is closed.
- **XPORT-6** The LiveView pages do not carry audio: the meter, the transcript
  and the controls are on the socket's control channel.
- **XPORT-7** The browser captures with acoustic echo cancellation and noise
  suppression enabled, and resamples to the format of XPORT-2 before sending.
- **XPORT-8** A frame that is not valid for its kind is refused without closing
  the socket when the call can continue, and the refusal is logged.
- **XPORT-9** The frames of a reply are written at the rate they play: each is
  written one frame interval after the deadline of the frame before it, and a
  timer that fires late does not move that deadline later. A run of audio starts
  `:playout_lead_ms` behind its deadline, so its first frames go out at once.
- **XPORT-10** The page plays the frames of a reply back to back, each scheduled
  where the one before it ended, and falls back on the clock only when they have
  fallen behind it. What the page has queued is discarded when the reply is
  interrupted (`specs/turn-taking.md`, TURN-4), and not when a turn ends.
- **XPORT-11** The page reads the captured track's settings back once capture
  has started and says in its log whether the browser applied acoustic echo
  cancellation, with what to do about it when it did not.
- **XPORT-12** The page resumes its audio context before it opens the
  microphone, and a context that does not come up running is said in the page's
  log as a capture that cannot start. A context can stay suspended where the
  page is embedded — a frame in an installed app on a phone — while the
  microphone and the worklet both succeed, and the capture then posts nothing at
  all.
- **XPORT-13** A capture whose worklet has posted no frames a second after it
  started is said in the page's log, with the context's state and whether the
  captured track is muted, so a capture that runs but carries nothing is told
  apart from one that never ran.
- **XPORT-14** The guard of XPORT-13 is not only the capture's first second:
  frames that stop coming while the call is live are said in the page's log the
  same way, once per run of silence, so a capture that runs for a moment and
  then nothing is told apart from one that works.
- **XPORT-15** Every change of the page's audio context state while a capture is
  live is said in the page's log, and a context that leaves `running` is resumed
  rather than left stopped — an interruption on a phone turns the capture off
  without a word otherwise. A context that will not come back is said to be one.

- **XPORT-16** A `text` control frame carries a message the user typed in its
  `text`, and the call takes it as a turn (`specs/turn-taking.md`, TURN-19); a
  frame with no text in it, and one sent before a call has started, is refused
  with a message and the socket stays open (XPORT-8).
- **XPORT-17** A call lives as long as its socket and not its capture:
  switching the microphone off stops the capture and leaves the call running,
  so a message typed after it is a turn of the same conversation.
- **XPORT-18** A call that ends of itself — its idle timeout
  (`specs/turn-taking.md`, TURN-9) — closes the socket it was started on, after
  the page has been told why it ended.

- **XPORT-19** A `reasoning` control message carries one piece of the model's
  reasoning for the turn it belongs to, in its `text`, and the page shows it in
  that turn's reasoning block as it arrives (`specs/conversation-view.md`,
  VIEW-2).

## Configuration

- `:stt_sample_rate` — 16000 (XPORT-2)
- `:max_frame_ms` — 100 (XPORT-2)
- `:playout_lead_ms` — 60 (XPORT-9), the lead a run of audio is written with:
  more than the jitter one frame interval carries and inside
  `:barge_in_silence_ms` (LAT-2), so a reply is continuous without a barge-in
  being late to go quiet.

## Out of scope

- WebRTC, Opus, and any codec other than uncompressed PCM.
- A jitter buffer for the network: the transport is a reliable ordered stream,
  so reordering and packet loss have nothing to conceal. The jitter a frame
  interval carries is the timer's and not the network's, and `:playout_lead_ms`
  (XPORT-9) is what absorbs it.
- More than one concurrent speaker on a call.
- Telephony (SIP, PSTN).

## Stored data

Audio exists in memory for the length of an utterance, and is written to disk
only by the record of a call that belongs to a session (`specs/recording.md`,
REC-4, REC-5). Nothing the transport itself holds outlives the call.

## Implementation

- `lib/voice_assistant/utterance.ex` — the frames written at the rate they play,
  and the lead a run of them begins with (XPORT-9)
- `lib/voice_assistant_web/call_socket.ex` — the control channel in, a typed
  message among it (XPORT-16), and the socket a call's own end closes
  (XPORT-18)
- `assets/js/voice.js`, `assets/js/lab.js` — the page's playout (XPORT-10), and
  the call the microphone is a switch on (XPORT-17)

## Tests

- `test/voice_assistant_web/call_socket_test.exs` (XPORT-1, XPORT-3, XPORT-4, XPORT-8) — the socket is mounted at the path the client dials and answers the transport's `connect/1`; a `start` message opens a call; outbound audio returns as a binary frame and control events as JSON text, among them a partial transcript and a final; a frame that is not valid for its kind is refused without closing the socket.
- `test/voice_assistant/call_test.exs` (XPORT-9) — the frames of a clause leave the socket at the rate they play: a run begins with `:playout_lead_ms` of them written at once, the rest behind them a frame interval apart, and a second of audio is written out in the second it plays rather than a millisecond more for every timer that fired late.
- No test: XPORT-10 — the page's playout is the browser's, and testing it needs a browser (XPORT-7).
- `test/voice_assistant/audio_test.exs` (XPORT-2) — the PCM16 16 kHz framing, 640 bytes for 20 ms and 3200 for the 100 ms cap.
- No test: XPORT-5 — a binary frame carries no call id at all (XPORT-2), so a socket has only the call it started and there is no wire form yet for a frame addressed elsewhere; it is decided with the session work (XPORT-1, `specs/auth.md`).
- No test: XPORT-6 — the page carrying the controls is a plain controller page, not a LiveView (`test/voice_assistant_web/controllers/page_controller_test.exs`), so there is nothing to keep silent yet.
- No test: XPORT-11 — what the browser did with the constraint is the browser's (`specs/turn-taking.md`, TURN-14 for what the call does instead).
- No test: XPORT-12 — resuming the page's audio context and the state it comes up in are the browser's, and testing them needs a browser (XPORT-7).
- No test: XPORT-13 — the frames a worklet posts, the context's state and the track's `muted` are all the browser's, and a test of them needs a browser (XPORT-7).
- No test: XPORT-14 — whether frames keep coming, and the state a context will resume into, are the browser's (XPORT-7).
- No test: XPORT-15 — the states a browser's audio context passes through are the browser's, and a test of them needs a browser (XPORT-7).
- `test/voice_assistant_web/call_socket_test.exs` (XPORT-16, XPORT-18) — a
  typed message is the call's turn and its reply comes back to the page, a
  frame with no text in it and one sent before a call started are refused
  without closing the socket, and a call that ends of itself closes its socket.
- `test/voice_assistant_web/call_socket_test.exs` (XPORT-19) — a piece of the
  model's reasoning reaches the page as a `reasoning` message carrying its text,
  beside the reply's own messages.
- No test: XPORT-17 — what the page does with the microphone, and that its
  socket outlives it, is the browser's, and testing it needs a browser
  (XPORT-7).
- No test: XPORT-7 — echo cancellation, noise suppression and resampling are the browser's and testing them needs a browser; the server sees only their output (XPORT-2).
