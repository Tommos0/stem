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
- **XPORT-4** Control messages are JSON text frames: state, partial transcript,
  final transcript, reply text, tool event and error.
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

- No test: XPORT-1 to XPORT-8 — no code yet; the socket is phase 2
  (`specs/plans/build-order.md`). Frame validation is tested at the channel
  level with a fake transport, so no browser is needed.
