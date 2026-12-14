# A call's hearing, switched while it runs

Status: Draft

A call's speech-to-text stage is chosen when the call starts — configuration
names a provider and a model, or a lab page's picker does (`specs/providers.md`,
PROV-6, PROV-14; `specs/lab.md`, LAB-7) — and every utterance of every turn that
call hears is transcribed by it. Comparing two recognisers therefore costs two
calls, and a conversation that has just started is the worst moment to have to
abandon: the session is there, the room is set up, and the question — does this
recogniser hear this room, in this language, right now — is answered an utterance
later. So a running call is pointed at another provider and model, and its next
utterance is transcribed by that one: the utterance being transcribed when the
switch lands finishes with the provider it has, nothing is restarted, and the
call — its session, its transcript, its turn — goes on as it was. It is the same
shape as the call's voice, switched mid-reply (`specs/voice-switch.md`, VOICE).

It is the assistant's own act, asked for in words like everything else it does.
The user says that the recogniser does not keep up, or that they are speaking
Dutch, and the model calls a tool (`specs/tools.md`, TOOL-1): the switch is a tool
call, not a control a page sends, so it needs no second interface beside the
conversation and it is authorised the way every other act of the call is — by the
grant the user made when the call started (TOOL-2). The tool's answer is what the
model is asked with next (PIPE-9), so the assistant can say what it did, or why
it could not, in its own words.

What makes a switch safe in the middle of a call is that speech to text is
already one stage per utterance (`specs/pipeline.md`, PIPE-2): a stage is opened
when the speech starts and closed when it ends, so a switch changes what the next
one is opened with rather than handing a stream over mid-hypothesis. And a
provider answers whether it could transcribe now before the switch is taken
(PROV-17), so a call is not left unable to hear — the one outcome worth ruling
out, because a call in the middle of a conversation has no second copy of it to
fall back on. What the page shows after a switch is the consequence the user
asked for: the partials of the next utterance arrive from the provider the call
hears with now, so a recogniser is compared by talking to it, and not by reading
about it.

## Requirements

- **HEAR-1** A running call is pointed at another speech-to-text provider and
  model while it runs, and that neither ends the call nor starts a new one.
- **HEAR-2** A switch applies from the next utterance on: the utterance being
  transcribed when it lands finishes with the provider it was opened with, and
  every utterance after it is transcribed by the provider and model the switch
  named.
- **HEAR-3** A switch that lands while an utterance is being transcribed leaves
  that utterance's own lines naming the provider and model it was opened with,
  and every line after it names the one the switch named (HEAR-2, LOG-9).
- **HEAR-4** The hypothesis a page is shown is the one the call hears with: the
  partial and the final of an utterance opened after a switch are the provider's
  the switch named (PROV-3, XPORT-4, VIEW-2).
- **HEAR-5** A switch naming a vendor or a model configuration does not offer for
  speech to text is refused with a message, and the call goes on hearing with the
  provider it had (LAB-7, LAB-8).
- **HEAR-6** A switch to a provider that could not transcribe now — a key that is
  not there (PROV-7), or a service on this machine that does not answer for the
  model (PROV-17) — is refused with that provider's own message, and the call
  goes on hearing with the provider it had.
- **HEAR-7** A switch changes no configuration, so a call started after it hears
  with the provider configuration gives the stage (PROV-6, LAB-9).
- **HEAR-8** A switch is asked for by the model as a tool call naming the vendor
  and the model, as a lab page's choice names them (TOOL-1, LAB-7).
- **HEAR-9** The tool answers the model with the provider and model the call now
  hears with, or with the reason the switch was refused, so what the user is told
  about it is the assistant's own speech (PIPE-9).
- **HEAR-10** The capability the tool declares is what the grant covers, so a
  call whose grant does not include it is offered no such tool and a request for
  it is answered as unavailable (TOOL-1, TOOL-2, TOOL-3).
- **HEAR-11** A switch that lands is a log line naming the provider and model the
  stage now hears with (LOG-1, LOG-2, LOG-8, LOG-9).
- **HEAR-12** A refused switch is a log line too, and neither a refusal nor a
  switch that lands ends the call or the reply in flight (LOG-1, PIPE-7).
- **HEAR-13** A call that runs no speech-to-text stage answers a switch as one it
  cannot make, and nothing changes (LAB-1).
- **HEAR-14** A switch is settled off the call's own process — the check that its
  provider could transcribe now asks a vendor or a service — so inbound frames and
  the reply's frames are written while it is checked (LAT-1, LAT-2, LOG-4).
- **HEAR-15** A running call offers the model a tool that answers what the call
  hears with now and which speech-to-text vendors and models configuration
  offers, so that a switch names a choice that exists instead of a guess
  (HEAR-5, TOOL-1).
- **HEAR-16** What that tool lists is exactly what a switch may name — every
  vendor and model configuration offers for speech to text, and no other — so a
  list is a list of choices and not a promise: it does not ask a vendor whether it
  answers now, and a listed provider the machine cannot reach is refused by the
  switch that tries it (HEAR-5, HEAR-6, LAB-7).
- **HEAR-17** The list is offered by the grant the switch is offered by, so a
  call that is offered no switch is offered no list either, and a call that runs
  no speech-to-text stage answers that it cannot hear (TOOL-1, TOOL-2, HEAR-10,
  HEAR-13).
- **HEAR-18** Reading the list opens no provider and touches nothing: it is
  configuration and the call's own state, so it costs the audio path nothing
  (LAT-1, LOG-4).

## Configuration

- `:tools` — the tool is one of the build's (`hearing:choose` is its capability),
  and the grant is what offers it (TOOL-1, TOOL-2), so a call that is to switch
  what it hears with has it in `granted:` beside the other capabilities.
- `:lab` — the speech-to-text vendors and models a switch may name are the ones
  configuration offers for `:stt` (LAB-7): a switch has no list of its own,
  because what a call may hear with is what a lab page may be run with.

## Terms

- **Hearing** — the call's speech-to-text stage: the provider and model an
  utterance is transcribed by.
- **Switch** — pointing a running call's speech-to-text stage at another provider
  and model, so that its next utterance is transcribed by that one.

## Stored data

A switch adds an event line to a recorded call's events (REC-6) with the fields
every event line has — its source, its kind, its text and its figures — and no new
field, and the record's first line goes on naming the stage as the call started it
(REC-3), so the recogniser a call began with stays there and each switch after it
is an event of the same record. The lines of an utterance's hypotheses already
carry their provider and model in their figures (LOG-9), so a record says which
stage heard what without a field being added: a record or a transcript written
before this change is read as it was, backward compatible, and nothing is
migrated.

## Out of scope

- Switching a running call's synthesis, model or detector: the voice's is
  `specs/voice-switch.md` (VOICE), and the model's and the detector's are changes
  of their own.
- A switch a page sends over the control channel, or a provider picker on the
  call page: the model asks for it (HEAR-8), and an interface beside the
  conversation is a change of its own.
- Re-transcribing an utterance that was already transcribed, or replacing a final
  another provider gave with one of the new provider's: a switch begins at the
  next utterance.
- A switch that outlives the call, or one that changes configuration: the next
  call hears with what configuration gives it (HEAR-7).
- Choosing a recogniser by itself: which one hears a room best is a measurement
  (`specs/latency.md`, LAT-8), and this only carries out the choice.

## Implementation

- `lib/voice_assistant/tools/hearing.ex` — the tool the model calls, its schema
  and the answer it gives (HEAR-8, HEAR-9, HEAR-13)
- `lib/voice_assistant/tools/hearings.ex` — the other tool, which answers what the
  call may hear with (HEAR-15 to HEAR-18)
- `lib/voice_assistant/call.ex` — the switch, the check it makes before taking it,
  the settings the next utterance is opened with, and the line it writes (HEAR-1
  to HEAR-7, HEAR-11, HEAR-12, HEAR-14, HEAR-15)
- `lib/voice_assistant/speech/stt.ex`, `speech/stt/groq.ex`,
  `speech/stt/sherpa.ex` — the answer whether a provider could transcribe now
  (PROV-17)
- `lib/voice_assistant/lab.ex` — the speech-to-text choice a switch is validated
  as, and the vendors and models a list is drawn from (HEAR-5, HEAR-16)
- `config/config.exs` — the grant that offers the tool and the list (HEAR-10,
  HEAR-17)

## Tests

- `test/voice_assistant/tools/hearing_test.exs` (HEAR-8, HEAR-9, HEAR-13) — the
  schema the model is offered names a vendor and a model; the call it reaches is
  the one it was given; its answer is the provider and model the call now hears
  with, or the reason a switch was refused; and a call that runs no speech-to-text
  stage is answered as one it cannot make.
- `test/voice_assistant/call_test.exs` (HEAR-1, HEAR-2, HEAR-4, HEAR-5, HEAR-6,
  HEAR-7, HEAR-11, HEAR-12, HEAR-14) — a running call is pointed at another
  recogniser and goes on; the utterance in flight is finished by the provider it
  was opened with and the next one is transcribed by the new one, whose partials
  reach the page; a vendor or model configuration does not offer is refused with a
  message and the call keeps the provider it had; a provider that could not
  transcribe now is refused with its own message and the call keeps hearing; the
  configuration is the same afterwards; a switch that lands is a line naming the
  new provider and model, and a refusal is a line too, with the reply going on;
  and the call answers while the new provider is being checked.
- `test/voice_assistant/call_test.exs` (HEAR-3) — a switch that lands while an
  utterance is being transcribed leaves that utterance's lines naming the provider
  it was opened with.
- `test/voice_assistant/tools/hearings_test.exs` (HEAR-15, HEAR-16, HEAR-18) — the
  schema the model is offered names no argument; the answer names the provider and
  model the call hears with now and every vendor and model configuration offers
  for speech to text and no other; the list is the one a switch accepts, so every
  entry it names can be switched to; and the list is answered while no vendor is
  asked anything, so no stage is opened for it.
- `test/voice_assistant/tools_test.exs` (HEAR-10, HEAR-17) — the build's own grant
  offers the hearing tool and the list, and a call granted the clock alone is
  offered neither.
- `test/voice_assistant/speech/stt/groq_test.exs`, `speech/stt/sherpa_test.exs`
  (PROV-17) — a provider answers whether it could transcribe now without being
  given audio and without a stage: a key that is not there is a reason, and a
  service asked against an in-process `Plug` answers for the model it has or says
  why not.
