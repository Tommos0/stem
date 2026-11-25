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

## Requirements

- **XPORT-1** A call is one WebSocket, opened with the user's session and the
  call id.
- **XPORT-2** Inbound audio is binary frames of PCM 16-bit little-endian mono at
  16 kHz, each at most 100 ms of audio.
- **XPORT-3** Outbound audio is binary frames in the same format.
- **XPORT-4** Control messages are JSON text frames: a `start` naming the call
  and, on a lab page, the vendor and model chosen for each stage it runs
  (`specs/lab.md`, LAB-7); and outbound, state, partial transcript, final
  transcript, reply text, tool event, error and a call log line
  (`specs/call-log.md`, LOG-2).
- **XPORT-5** A frame addressed to a call other than the socket's own is refused
  and the socket is closed.
- **XPORT-6** The LiveView pages do not carry audio: the meter, the transcript
  and the controls are on the socket's control channel.
- **XPORT-7** The browser captures with acoustic echo cancellation and noise
  suppression enabled, and resamples to the format of XPORT-2 before sending.
- **XPORT-8** A frame that is not valid for its kind is refused without closing
  the socket when the call can continue, and the refusal is logged.

## Configuration

- `:stt_sample_rate` — 16000 (XPORT-2)
- `:max_frame_ms` — 100 (XPORT-2)

## Out of scope

- WebRTC, Opus, and any codec other than uncompressed PCM.
- A jitter buffer or packet-loss concealment: the transport is a reliable
  ordered stream, so neither has anything to do.
- More than one concurrent speaker on a call.
- Telephony (SIP, PSTN).

## Stored data

Nothing is stored: audio exists in memory for the length of an utterance, and is
never written to disk (`specs/conversation.md`, CONV-6).

## Tests

- `test/voice_assistant_web/call_socket_test.exs` (XPORT-1, XPORT-3, XPORT-4, XPORT-8) — the socket is mounted at the path the client dials and answers the transport's `connect/1`; a `start` message opens a call; outbound audio returns as a binary frame and control events as JSON text, among them a partial transcript and a final; a frame that is not valid for its kind is refused without closing the socket.
- `test/voice_assistant/audio_test.exs` (XPORT-2) — the PCM16 16 kHz framing, 640 bytes for 20 ms and 3200 for the 100 ms cap.
- No test: XPORT-5 — a binary frame carries no call id at all (XPORT-2), so a socket has only the call it started and there is no wire form yet for a frame addressed elsewhere; it is decided with the session work (XPORT-1, `specs/auth.md`).
- No test: XPORT-6 — the page carrying the controls is a plain controller page, not a LiveView (`test/voice_assistant_web/controllers/page_controller_test.exs`), so there is nothing to keep silent yet.
- No test: XPORT-7 — echo cancellation, noise suppression and resampling are the browser's and testing them needs a browser; the server sees only their output (XPORT-2).
