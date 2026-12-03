# Operating Elia

Status: Implemented

Elia is the coding agent on this machine: it does work in a project folder and
says what it did. Stem is the voice in front of it, and what Stem is given is one
tool. `ask_elia` takes a sentence and answers a sentence — the text is what the
caller wants Elia to know or do, and the answer is Elia's own, written by an
operator session on Elia's side that starts chats, reads what they are doing and
answers what they are waiting for. So a caller says *implement this in the Stem
project* and Elia starts a chat with that task; asking the same tool again is how
its progress is learned, and how an approval or a follow-up is carried.

None of Elia's object model reaches this side — no chat, no call, no id — so
nothing here changes when Elia gains an operation, and nothing here can reach the
machine: the tool posts text to one route and reads the reply.

The grant is the authorisation, as for every tool on the audio path (TOOL-4):
nobody can be asked to click mid-sentence, so what a call may do is settled
before it starts. Elia's turn is longer than any tool that answers locally —
`ask_elia` is the slow tool LAT-5's filler was written for and left unbuilt — so
it is an asynchronous tool (`specs/async-conversation.md`, ASYNC-1): its call
starts a background task and the model is told at once that Elia is on it, the
conversation goes on, and Elia's reply is presented when the call is free. Its
deadline is therefore no longer the turn's (TOOL-5) but the call's task
deadline, `:task_timeout_ms` (ASYNC-14, TOOL-9), and a task that outlives it is
presented as a timeout like any other result.

## Requirements

- **ELIA-1** A tool is offered under the name `ask_elia`, declares the capability
  `elia:operate`, and is offered to the model only when the call's grant covers
  that capability (TOOL-1).
- **ELIA-2** The tool's schema takes one string argument: the text for Elia.
- **ELIA-3** `run/2` posts that text to Elia's API as one plain-text request whose
  body is the text, and the reply's body is the tool's result.
- **ELIA-4** A request for the tool when the grant does not cover `elia:operate`
  is answered as unavailable, and no request is made to Elia (TOOL-3).
- **ELIA-5** Elia's address and its token come from configuration; the token is
  kept outside the tree and never committed to it (AUTH).
- ~~**ELIA-6** A call is deadlined by the tools' timeout; one that outlives it is
  answered to the model as a timeout, and the assistant says so in speech
  (TOOL-5).~~ Retired: `ask_elia` is asynchronous, so the turn's deadline no
  longer applies to it; its deadline is the task deadline of ASYNC-14 (TOOL-9).
- ~~**ELIA-7** A call answered as a timeout is not retried and not queued by the
  tool: Elia's own turn carries on, and the tool is called again to learn what
  became of it.~~ Retired: a call is no longer answered as a timeout by the
  turn; a task past its deadline is presented as a timeout result (ASYNC-14).
- **ELIA-8** Elia's refusals are answered distinctly — Elia unreachable, its
  token refused, a request of its own still running, and a request with no text —
  so the assistant can say which happened.
- **ELIA-9** A reply longer than the tools' output limit is truncated for the
  model with the truncation stated in what the model receives (TOOL-8).
- **ELIA-10** The tool's result is Elia's reply and nothing else: no transcript
  of Elia's chat, no second request, and no summary written by the tool itself.
- **ELIA-11** The tool sends through a client taken from configuration, so a test
  offers an in-process `Plug` in Elia's place and no test reaches the network
  (HARNESS).

## Terms

- **Capability** — `elia:operate` is the capability this tool declares, and it is
  a coarse grant: it covers *every* operation Elia's API offers. Granting it
  authorises Elia to start a chat that writes files, to be followed, to be
  answered when it is waiting, and to be stopped — all of it without being asked
  again. TOOL-4's rule that a capability should be as narrow as the task is why
  this is worth saying out loud: responsibility for what Elia does passes to the
  grant the moment a call starts, and the granted scope is a whole project.
- **Caller** — whoever is talking to Stem. The tool's text is what the caller
  said, and the assistant is who speaks the reply.

## Configuration

- `:elia_url` — the route ELIA-3 posts to.
- `:elia_token` — the token ELIA-5 sends, read from the environment.
- `:task_timeout_ms` — the deadline of a background task (ASYNC-14), which is
  what bounds a call of this tool now that it is asynchronous (TOOL-9).
- `:tool_filler_after_ms` (1500) — LAT-5's filler, which no tool has yet been
  slow enough to need.
- `:tool_output_limit` — the truncation of ELIA-9 (TOOL-8).

## Out of scope

- Streaming, polling or any push from Elia beyond the one reply a task waits
  for: calling the tool again is how progress is learned, and a caller that
  wants to know asks.
- The assistant announcing that it is asking Elia: a tool call's filler is
  LAT-5's, and an announcement before one is not it.
- Elia's operations themselves — making, reading, answering, stopping a chat.
  They are Elia's own behaviour and this side knows none of them; the tool
  carries text either way.
- Which capabilities are safe to grant to a voice assistant, and what a grant
  should cover: `specs/plans/build-order.md` phase 8 settles it, and this spec
  adds the second tool that acts beyond the process.
- Elia working in the folder an application is running from: a chat Elia starts
  from this tool works in a worktree of its project rather than in the project's
  own folder.

## Implementation

- `lib/voice_assistant/tools/elia.ex` — the tool, its capability and its request
  (ELIA-1 to ELIA-3, ELIA-5, ELIA-8, ELIA-10, ELIA-11)
- `lib/voice_assistant/tools.ex` — the grant that decides whether it is offered
  (ELIA-1, ELIA-4)
- `lib/voice_assistant/pipeline.ex` — what the model is told when a result is
  too long (ELIA-9)
- `lib/voice_assistant/call.ex` — the background task the tool runs in, and its
  deadline (ASYNC-3, ASYNC-14)

## Tests

- `test/voice_assistant/tools/elia_test.exs` (ELIA-1, ELIA-2, ELIA-3, ELIA-4,
  ELIA-5, ELIA-8, ELIA-10, ELIA-11) — the capability it needs and the
  offer that follows from the grant and no more, the schema's one string
  argument, the text posted as one plain-text request carrying the configured
  address and token, Elia's reply being the tool's whole result, a call that was
  not offered it not finding it by name, each of Elia's refusals answered
  distinctly, Elia out of reach answered as unreachable, and a request that
  failed not retried, and the tool declaring itself asynchronous — all against an in-process `Plug` in Elia's place, so no
  test reaches the network (HARNESS).
- `test/voice_assistant/tools_test.exs` (ELIA-9) — the truncation of TOOL-8 is
  the turn's and not this tool's, and this tool adds none of its own: what that
  file covers for a tool is what covers this one.
