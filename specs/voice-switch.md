# A call's voice, switched while it runs

Status: Draft

A call's synthesis stage is chosen when the call starts — configuration names a
vendor, a model and a voice, or a lab page's picker does (`specs/providers.md`,
PROV-6, PROV-14; `specs/lab.md`, LAB-7) — and every clause of every reply that
call speaks is spoken by it. Comparing two voices therefore costs two calls, and
a conversation that has just started is the worst moment to have to abandon it:
the session is there, the room is set up, and the question — how does this voice
sound in this room, on this sentence — is answered a clause later. So a running
call is pointed at another voice, and its next clause is spoken by that one: the
clause already being synthesized or played is not asked for again, nothing is
restarted, and the call — its session, its transcript, its turn — goes on as it
was.

It is the assistant's own act, asked for in words like everything else it does.
The user says the voice is too fast, or that they would rather hear Dutch, and
the model calls a tool (`specs/tools.md`, TOOL-1): the switch is a tool call, not
a control a page sends, so it needs no second interface beside the conversation
and it is authorised the way every other act of the call is — by the grant the
user made when the call started (TOOL-2). The tool's answer is what the model is
asked with next (PIPE-9), so the assistant can say what it did, or why it could
not, in its own words.

What makes a switch safe in the middle of a reply is that the stage is already
one clause at a time (PROV-5, PROV-12), and that a provider says when it cannot
be opened at all: a key that is not there (PROV-7), a service on this machine
that does not answer (`specs/piper.md`, PIPER-6; `specs/sherpa.md`, SHERPA-5). So
a switch is settled before it is taken, and a voice the call cannot speak with
is a message rather than a call that has lost its voice — the one outcome worth
ruling out, because a call in the middle of a conversation has no second copy of
it to fall back on.

## Requirements

- **VOICE-1** A running call is pointed at another synthesis provider, model or
  voice while it runs, and that neither ends the call nor starts a new one.
- **VOICE-2** A switch applies from the next clause on: the clause being
  synthesized or spoken when it lands is not asked for again, and every clause
  the stage is given after it — in that reply and in the replies after it — is
  spoken by the provider and voice the switch named.
- **VOICE-3** A switch naming a vendor, model or voice configuration does not
  offer for synthesis is refused with a message, and the call goes on speaking
  with the provider it had (LAB-7, LAB-8).
- **VOICE-4** A switch to a provider that cannot be opened — no key (PROV-7), or
  a service on this machine that does not answer (PIPER-6, SHERPA-5) — is
  refused with that provider's own message, and the call goes on speaking with
  the provider it had.
- **VOICE-5** A switch changes no configuration, so a call started after it
  speaks with the provider configuration gives the stage (PROV-6, LAB-9).
- **VOICE-6** A switch is asked for by the model as a tool call naming the
  vendor, the model and — for synthesis — the voice, as a lab page's choice
  names them (TOOL-1, LAB-7).
- **VOICE-7** The tool answers the model with the provider, model and voice the
  call now speaks with, or with the reason the switch was refused, so what the
  user is told about it is the assistant's own speech (PIPE-9).
- **VOICE-8** The capability the tool declares is what the grant covers, so a
  call whose grant does not include it is offered no such tool and a request for
  it is answered as unavailable (TOOL-1, TOOL-2, TOOL-3).
- **VOICE-9** A switch that lands is a log line naming the provider, model and
  voice the stage now runs with (LOG-1, LOG-2, LOG-8, LOG-9).
- **VOICE-10** A refused switch is a log line too, and neither a refusal nor a
  switch that lands ends the call or the reply in flight (LOG-1, PIPE-7).
- **VOICE-11** A call that runs no synthesis stage answers a switch as one it
  cannot make, and nothing changes.
- **VOICE-12** Nothing on the audio path waits on a switch: the provider is
  checked off the call's own process, so inbound frames and the reply's frames
  are written while it is checked (LAT-1, LAT-2, LOG-4).
- **VOICE-13** A running call offers the model a tool that answers what the call
  speaks with now and which synthesis vendors, models and voices configuration
  offers, so that a switch names a choice that exists instead of a guess
  (VOICE-3, TOOL-1).
- **VOICE-14** What that tool lists is exactly what a switch may name — every
  vendor, model and voice configuration offers for synthesis, and no other — so
  a list is a list of choices and not a promise: it does not ask a vendor whether
  it answers now, and a listed voice the machine cannot reach is refused by the
  switch that tries it (VOICE-3, VOICE-4, LAB-7).
- **VOICE-15** The tool is offered by the grant the switch is offered by, so a
  call that is offered no switch is offered no list either, and a call that runs
  no synthesis stage answers that it has no voice (TOOL-1, TOOL-2, VOICE-8,
  VOICE-11).
- **VOICE-16** Reading the list opens no provider and touches nothing: it is
  configuration and the call's own state, so it costs the audio path nothing
  (LAT-1, LOG-4).

## Configuration

- `:tools` — the tool is one of the build's (`voice:choose` is its capability),
  and the grant is what offers it (TOOL-1, TOOL-2), so a call that is to switch
  voice has it in `granted:` beside the other capabilities.
- `:lab` — the synthesis vendors, models and voices a switch may name are the
  ones configuration offers for `:tts` (LAB-7): a switch has no list of its own,
  because what a call may speak with is what a lab page may be run with
  (PIPER-9, SHERPA-15).

## Terms

- **Switch** — pointing a running call's synthesis stage at another provider,
  model or voice, so that its next clause is spoken by that one.

## Stored data

A switch adds an event line to a recorded call's events (REC-6) with the fields
every event line has — its source, its kind, its text and its figures — and no
new field, and the record's first line goes on naming the stage as the call
started it (REC-3), so the voice a call began with stays there and each switch
after it is an event of the same record: a record written before this change is
read as it was, backward compatible and needing no migration. The tool call that
asked for it and the answer it gave are the transcript's, as every tool call's
are (TOOL-7, CONV-2), and no kind of line is added to it.

## Out of scope

- Switching a running call's speech to text, model or detector: speech to text
  has a spec of its own now (`specs/hearing.md`, HEAR), and the model's and the
  detector's are changes of their own.
- Re-speaking a clause in the new voice, or replaying a reply already spoken: a
  switch begins at the next clause.
- A switch a page sends over the control channel, or a voice picker on the call
  page: the model asks for it (VOICE-6), and an interface beside the
  conversation is a change of its own.
- A switch that outlives the call, or one that changes configuration: the next
  call speaks with what configuration gives it (VOICE-5).
- Choosing a voice by itself: which voice fits a machine is a measurement
  (`specs/latency.md`, LAT-8), and this only carries out the choice.

## Implementation

- `lib/voice_assistant/tools/voice.ex` — the tool the model calls, its schema and
  the answer it gives (VOICE-6, VOICE-7, VOICE-8)
- `lib/voice_assistant/tools/voices.ex` — the other tool, which answers what the
  call may speak with (VOICE-13 to VOICE-16)
- `lib/voice_assistant/call.ex` — the switch, the check it makes before taking
  it, and the line it writes (VOICE-1 to VOICE-5, VOICE-9 to VOICE-12)
- `lib/voice_assistant/utterance.ex` — a reply in flight handing the switch to
  its stage (VOICE-2)
- `lib/voice_assistant/speech/tts.ex`, `speech/tts/stream.ex` — the provider the
  clauses after a switch are asked of (VOICE-2)
- `lib/voice_assistant/lab.ex` — the synthesis choice a switch is validated as,
  and the vendors and voices a list is drawn from (VOICE-3, VOICE-14)

## Tests

- `test/voice_assistant/tools/voice_test.exs` (VOICE-6, VOICE-7, VOICE-11) — the
  schema the model is offered names a vendor, a model and a voice; the call it
  reaches is the one it was given; its answer is the voice the call now speaks
  with, or the reason a switch was refused; and a call that runs no synthesis
  stage is answered as one it cannot make.
- `test/voice_assistant/call_test.exs` (VOICE-1, VOICE-3, VOICE-4, VOICE-5,
  VOICE-9, VOICE-10, VOICE-12) — a running call is pointed at another voice and
  goes on; a vendor, model or voice configuration does not offer is refused with
  a message and the call keeps the voice it had; a provider that cannot be
  opened is refused with its own message and the call keeps speaking; the
  configuration is the same afterwards; a switch that lands is a line naming the
  new provider, model and voice, and a refusal is a line too, with the reply
  going on; and the call answers while the new provider is being checked.
- `test/voice_assistant/call_test.exs` (VOICE-2) — a reply in flight is switched
  between two clauses: the clause in flight is spoken by the provider it was
  asked for with, and the next one by the provider the switch named.
- `test/voice_assistant/speech/tts_test.exs` (VOICE-2) — a stage switched
  between clauses asks the next clause of the provider it was switched to and
  finishes the one in flight with the provider before it.
- `test/voice_assistant/tools/voices_test.exs` (VOICE-13, VOICE-14, VOICE-16) —
  the schema the model is offered names no argument; the answer names the voice
  the call speaks with now and every vendor, model and voice configuration offers
  for synthesis and no other; the list is the one a switch accepts, so every
  entry it names can be switched to; the list is answered while no vendor is
  asked anything, so no stage is opened for it; and a call with no synthesis
  stage is answered that it has no voice.
- `test/voice_assistant/tools_test.exs` (VOICE-8, VOICE-15) — the build's own
  grant offers the voice tool and the list, and a call granted the clock alone is
  offered neither.
