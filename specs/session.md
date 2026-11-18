# Call sessions

Status: Draft

A call is a process, and processes are the whole reason this is written in
Elixir. One per call, registered by id, holding the socket, the conversation and
the utterance trees it starts — so a call's audio never queues behind another
call's compile, and what belongs to one conversation is in one place to be
shut down. The supervision choice is the interesting one: a call's child spec is
temporary. Restarting a call into a conversation whose client has gone produces
a process talking to nobody, spending the user's money, and a "restart intensity"
that means the next real call is refused. A call that crashes is dead, and says
so in its transcript.

## Requirements

- **SESS-1** A call is a process under a `DynamicSupervisor`, registered by call
  id.
- **SESS-2** A call's child spec is temporary: a call that crashes is not
  restarted.
- **SESS-3** A call that ends, whether it finished or crashed, writes its final
  state to its transcript with the reason.
- **SESS-4** Concurrent calls are capped per user, and a call over the cap is
  refused with a reason the client is told.
- **SESS-5** A call owns the utterance trees it starts and shuts them down when
  it ends.
- **SESS-6** An utterance still running when its call ends is terminated, and
  the usage it had already incurred is recorded.

## Terms

- **Call** — one conversation over one WebSocket, from the socket opening to it
  closing or going idle.

## Out of scope

- Moving a call to another node, or surviving a server restart with the call
  still live: a restart ends the call, and the transcript says so.
- Reattaching a browser tab to a call that is already running.

## Tests

- `test/voice_assistant/call_test.exs` (SESS-1, SESS-2) — a call is started under the call supervisor and registered by its id, its child spec is temporary, and closing it takes it out of the registry.
- No test: SESS-3, SESS-5, SESS-6 — what a call leaves behind when it ends is the transcript and the utterance accounting, both phase 7 (`specs/conversation.md`, CONV).
- No test: SESS-4 — the per-user cap arrives with users and keys (phase 7, `specs/auth.md`).
