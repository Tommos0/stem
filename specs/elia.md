# Operating Elia

Status: Implemented

Elia is the coding agent on this machine: it does work in a project folder and
says what it did. Stem is the voice in front of it, and what Stem is given is two
tools. `ask_elia` takes a sentence and answers a sentence in the topic the
session is on, and `start_elia_topic` takes a sentence and opens a new one. A
topic is an operator chat on Elia's side: a chat that starts chats with tasks,
reads what they are doing and answers what they are waiting for. So a caller says
*implement this in the Stem project* and Elia starts a chat with that task;
asking `ask_elia` again is how its progress is learned and how an approval or a
follow-up is carried, and a caller who turns to something else gets a topic of
its own rather than a longer conversation with a stranger's history in it.

Elia's Operator API (`specs/operator-api.md`, EAPI) is a door rather than a
call: a text is accepted at once, the answer to the request is the id of the
operator chat it went to, and the operator's answer is read from that chat's
messages once its turn has written it. So both tools post and then read, and the
conversation on Elia's side is the one the id names: every ask goes to the
session's active topic (ELIA-12, ELIA-13) until `start_elia_topic` makes another
chat the topic (ELIA-16).

None of Elia's other objects reach this side — no message list, no call, and no
chat handed to the model — so nothing here changes when Elia gains an operation,
and nothing here can reach the machine: the tools post text to one route, read
the chat they started, and know no other.

The grant is the authorisation, as for every tool on the audio path (TOOL-4):
nobody can be asked to click mid-sentence, so what a call may do is settled
before it starts. Elia's turn is longer than any tool that answers locally —
`ask_elia` is the slow tool LAT-5's filler was written for and left unbuilt — so
both tools are asynchronous (`specs/async-conversation.md`, ASYNC-1): a call
starts a background task and the model is told at once that Elia is on it, the
conversation goes on, and Elia's reply is presented when the call is free. Their
deadline is therefore no longer the turn's (TOOL-5) but the call's task
deadline, `:task_timeout_ms` (ASYNC-14, TOOL-9), and a task that outlives it is
presented as a timeout like any other result. That deadline is what bounds the
read too: a chat whose turn has not answered by then is a timeout and not
another way to wait.

## Requirements

- **ELIA-1** A tool is offered under the name `ask_elia`, declares the capability
  `elia:operate`, and is offered to the model only when the call's grant covers
  that capability (TOOL-1).
- **ELIA-2** The tool's schema takes one string argument: the text for Elia.
- **ELIA-3** `run/2` posts that text to Elia's Operator API as one plain-text
  request whose body is the text — one request, and never a second one for a
  text that was posted — and the answer is `202` with the id of the operator chat
  the text became a message in; the tool reads that chat's messages from the API
  and answers the operator's reply as its result.
- **ELIA-4** A request for the tool when the grant does not cover `elia:operate`
  is answered as unavailable, and no request is made to Elia (TOOL-3).
- **ELIA-5** Elia's address and its token come from configuration, and the
  messages route is built from the same address, so one setting names both; the
  token is kept outside the tree and never committed to it (AUTH).
- ~~**ELIA-6** A call is deadlined by the tools' timeout; one that outlives it is
  answered to the model as a timeout, and the assistant says so in speech
  (TOOL-5).~~ Retired: `ask_elia` is asynchronous, so the turn's deadline no
  longer applies to it; its deadline is the task deadline of ASYNC-14 (TOOL-9).
- ~~**ELIA-7** A call answered as a timeout is not retried and not queued by the
  tool: Elia's own turn carries on, and the tool is called again to learn what
  became of it.~~ Retired: a call is no longer answered as a timeout by the
  turn; a task past its deadline is presented as a timeout result (ASYNC-14).
- **ELIA-8** Elia's refusals are answered distinctly — Elia unreachable, its
  token refused, a request with no text, a text Elia will not take, a chat that
  is not there, a chat with no room for another text — so the assistant can say
  which happened.
- **ELIA-9** A reply longer than the tools' output limit is truncated for the
  model with the truncation stated in what the model receives (TOOL-8).
- **ELIA-10** A tool's result is the operator's reply and nothing else: not its
  reasoning, not the calls it made, not a second reply, and no summary written by
  the tool itself.
- **ELIA-11** The tools send and read through a client taken from
  configuration, so a test offers an in-process `Plug` in Elia's place and no
  test reaches the network (HARNESS).
- **ELIA-12** A call's asks go to its session's active topic: an ask made when
  the session has no topic posts with no chat named, which starts an operator
  chat, and makes that chat the topic; every later ask posts with the topic's id
  and so continues it. The topic's id is the tools' and is not given to the model
  (ELIA-2).
- **ELIA-13** The active topic is the session's: it is kept in the session's own
  directory, so a later call in that session asks the chat its earlier call did,
  and a session that has asked Elia nothing has no topic.
- **ELIA-14** A tool's reply is the operator chat's own assistant message
  written after the text, and the last of them once its turn is no longer
  running: a message a running turn is still writing is not the reply, a turn
  that ends without the operator saying anything is answered as no reply, and a
  chat that has not answered by the task deadline is a timeout like any other
  task (ASYNC-14).
- **ELIA-15** A second tool is offered under the name `start_elia_topic`,
  declares the capability `elia:operate`, is offered only when the call's grant
  covers it (TOOL-1), and takes one string argument: the text for Elia.
- **ELIA-16** `start_elia_topic` posts its text with no chat named — which
  starts an operator chat (EAPI-4) — and makes that chat the session's active
  topic before answering the operator's reply as `ask_elia` answers one (ELIA-8,
  ELIA-14). The chat that was the topic is left as it is in Elia's chats: it is
  not stopped, marked done or sent to, and nothing about it is answered but its
  own reply.

## Terms

- **Capability** — `elia:operate` is the capability these tools declare, and it is
  a coarse grant: it covers *every* operation Elia's API offers. Granting it
  authorises Elia to start a chat that writes files, to be followed, to be
  answered when it is waiting, and to be stopped — all of it without being asked
  again. TOOL-4's rule that a capability should be as narrow as the task is why
  this is worth saying out loud: responsibility for what Elia does passes to the
  grant the moment a call starts, and the granted scope is a whole project.
- **Call** — one conversation over one WebSocket, from the socket opening to it
  closing or going idle (`specs/session.md`, SESS): the unit whose task deadline
  bounds the wait for a reply (ELIA-14).
- **Caller** — whoever is talking to Stem. A tool's text is what the caller said,
  and the assistant is who speaks the reply.
- **Session** — the conversation that outlives the calls held over it
  (`specs/conversation.md`, CONV): the thing a topic belongs to (ELIA-13).
- **Active topic** — the operator chat a session's asks go to (ELIA-12): the
  conversation with Elia that the caller is having. `ask_elia` continues it, and
  `start_elia_topic` replaces it with a new one (ELIA-16).

## Configuration

- `:elia_url` — the route ELIA-3 posts to; its chat's messages route is that
  address's `/chats/<id>/messages`.
- `:elia_token` — the token ELIA-5 sends, read from the environment.
- `:elia_poll_ms` (500) — how often the read of ELIA-3 is repeated while the
  operator's turn runs.
- `:task_timeout_ms` — the deadline of a background task (ASYNC-14), which is
  what bounds a call of these tools now that they are asynchronous (TOOL-9).
- `:tool_filler_after_ms` (1500) — LAT-5's filler, which no tool has yet been
  slow enough to need.
- `:tool_output_limit` — the truncation of ELIA-9 (TOOL-8).

## Out of scope

- A push of any kind from Elia, SSE included: the task reads the chat until its
  turn has answered, and that read stops with the task.
- Following an operator chat beyond the read a tool makes: a session's watch is
  the exception and is its own (MON-1); what became of a text after its task
  ended, with no watch on it, is the chat's own and the next ask in that topic
  reads it there.
- Going back to a topic that is no longer active, listing a session's topics and
  naming one: a topic is changed by starting a new one (ELIA-16), and an earlier
  one is reached on Elia's side, where its chat list is.
- Elia's reasoning and the calls it made: the API answers them, and the tools
  drop them (ELIA-10).
- The assistant announcing that it is asking Elia: a tool call's filler is
  LAT-5's, and an announcement before one is not it.
- Elia's operations themselves — making, reading, answering, stopping a chat.
  They are Elia's own behaviour and this side knows none of them; the tools
  carry text either way.
- Which capabilities are safe to grant to a voice assistant, and what a grant
  should cover: `specs/plans/build-order.md` phase 8 settles it, and this spec
  adds the second tool that acts beyond the process.
- Elia working in the folder an application is running from: a chat Elia starts
  from these tools works in a worktree of its project rather than in the
  project's own folder.

## Stored data

One thing is stored, and it is not in the transcript: the session's active
topic, in a file of its own in the session's directory (`specs/conversation.md`,
CONV-2), holding its operator chat's id and nothing else.

A session saved before this change has no such file. That reads as a session
with no topic — no code wrote the file before, so the older shape is an absent
file rather than a different content, and there is nothing to migrate. A file
that holds something which is not a chat id is read as no topic, and the next
ask starts a chat and rewrites it.

The files a session's watch keeps are that watch's (`specs/monitor.md`, MON-11)
and not these tools'. Nothing else is kept on this side: the queue of texts and
the message a running turn is writing are Elia's, held by its session and
stored nowhere (EAPI-25, EAPI-28).

## Implementation

- `lib/voice_assistant/tools/elia.ex` — what the two tools share: the text they
  post, the chat they read, the reply they answer and the topic they keep
  (ELIA-3, ELIA-5, ELIA-8, ELIA-10, ELIA-11, ELIA-14)
- `lib/voice_assistant/tools/elia/ask.ex`, `lib/voice_assistant/tools/elia/topic.ex` —
  the two tools the model is offered: their capability, their schemas and which
  chat they name (ELIA-1, ELIA-2, ELIA-12, ELIA-15, ELIA-16)
- `lib/voice_assistant/session.ex` — where the session's topic is kept
  (ELIA-12, ELIA-13)
- `lib/voice_assistant/tools.ex` — the grant that decides whether they are
  offered (ELIA-1, ELIA-4, ELIA-15)
- `lib/voice_assistant/pipeline.ex` — what the model is told when a result is
  too long (ELIA-9)
- `lib/voice_assistant/call.ex` — the background task they run in, and its
  deadline (ASYNC-3, ASYNC-14)

## Tests

- `test/voice_assistant/tools/elia_test.exs` (ELIA-1, ELIA-2, ELIA-3, ELIA-4,
  ELIA-5, ELIA-8, ELIA-10, ELIA-11, ELIA-12, ELIA-13, ELIA-14, ELIA-15,
  ELIA-16) — the capability both tools need and the offer that follows from the
  grant and no more, each schema's one string argument, the text posted as one
  plain-text request carrying the configured address and token, the chat the
  answer names being read and the operator's reply being the whole result, a
  request that failed not posted again, an ask with no topic starting one and
  the next ask continuing it, a later call in the session asking the same chat,
  a new topic being started and kept while the old one is left alone, each of
  Elia's refusals answered distinctly, Elia out of reach answered as unreachable,
  a turn that says nothing answered as no reply, and both tools declaring
  themselves asynchronous — all against an in-process `Plug` in Elia's place, so
  no test reaches the network (HARNESS).
- `test/voice_assistant/tools_test.exs` (ELIA-9) — the truncation of TOOL-8 is
  the turn's and not this tool's, and these tools add none of their own: what
  that file covers for a tool is what covers them.
