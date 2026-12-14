# Specs

Stem is spec-driven: each feature has a Markdown spec here describing the
behaviour it must have. The spec is the source of truth; code and tests follow
it.

## Workflow

1. **Change the spec first.** New feature: add a file. Changed behaviour: edit
   the requirements it affects. Keep the change reviewable on its own.
2. **Get the spec approved.** Stop and ask the user to approve the drafted spec
   before implementing it, unless the user explicitly asked to skip the approval
   for this change. Wait for that approval before touching code or tests.
3. **Implement** the change in code.
4. **Test** each new or changed requirement. Mention the requirement ID in the
   test name or a comment (e.g. `# TURN-3`) so the two can be traced.
5. **Keep them in sync.** If code and spec disagree, one of them is a bug: fix
   the code, or update the spec deliberately.

## Format

Each spec follows the same shape:

```markdown
# <Feature name>

Status: Implemented | Draft | Planned | Retired

<One paragraph: what the feature is and why it exists.>

## Requirements

- **<PREFIX>-1** <One testable statement, in present tense.>
- **<PREFIX>-2** ...

## Configuration        (optional)
## Terms                (optional glossary)
## Out of scope         (optional)
## Stored data          (when a change alters a stored shape)
## Implementation       (modules that implement it)
## Tests                (test files that cover it)
```

Requirement IDs are stable: never renumber or reuse one. Retire a requirement
by striking it through (`~~**X-4** ...~~ Removed: <reason>`) rather than
deleting it.

## Rules

`specs/spec-hygiene.md` (SPEC) owns the rules below; they are what keeps the
corpus coherent, and `test/voice_assistant/spec_hygiene_test.exs` fails the
suite on the ones a machine can decide. A violation is fixed in the change that
introduces it.

- **Identity.** A requirement is `<PREFIX>-<n>`, the prefix this file's index
  row gives it (SPEC-1). Every ID names exactly one requirement (SPEC-2); an ID
  is never renumbered or reused, and a requirement added later takes the next
  unused number of its prefix (SPEC-3). Retiring keeps the number and spends it
  forever (SPEC-4).
- **Retirement.** A retired requirement stays where it is, struck through
  (`~~`), keeps its ID and says why in the same entry, after `Retired:`,
  `Removed:` or `Superseded by`; a spec whose requirements are all retired says
  `Status: Retired` (SPEC-5), and its index row says so (SPEC-7).
- **Status.** The `Status:` line is exactly one of `Implemented`, `Draft`,
  `Planned` or `Retired` — the one word and nothing else. What the status needs
  to explain goes on the lines below it (SPEC-6).
- **Index.** Every file in `specs/` other than this one, and every file in
  `specs/plans/`, is listed here: a spec as a row of the table with its prefix,
  a plan under `## Plans` (SPEC-8). Every row's link resolves, and its prefix is
  the one the file's IDs use (SPEC-9).
- **Shape.** A spec is a title, a `Status:` line, a paragraph saying what the
  feature is and why, and `## Requirements`. The only other sections are
  `Configuration`, `Terms` (a glossary), `Out of scope`, `Stored data`,
  `Implementation` and `Tests`; subheadings within them are free (SPEC-10). A
  change that alters a shape that outlives the process says which it is in
  `## Stored data` — backward compatible, or needing migration (SPEC-11).
- **A requirement** is one testable statement of behaviour, in the present tense
  (SPEC-12), and holds only that statement: rationale, history, incidents, line
  numbers, chat ids and measured timings belong in the intro, the section's
  prose, a doc or the commit (SPEC-13). `Out of scope` lists what is
  deliberately not required, and no requirement is defined in it (SPEC-14).
- **Cross-references.** A `PREFIX-n` is one some spec defines — a retired
  requirement counts as defined — or a bare prefix, or a range within one
  prefix; never a number that names a different requirement than the one meant
  (SPEC-15).
- **Traceability.** Every requirement is accounted for by a test file that
  exists, named in a `## Tests` section, or by a `No test:` line in its own
  spec's section saying why; a retired requirement is exempt, and every path a
  section names under `test/` is there (TRACE,
  `specs/test-traceability.md`). `test/voice_assistant/spec_tests_test.exs`
  fails the suite on the rest.
- **The lint** is `test/voice_assistant/spec_hygiene_test.exs` (SPEC-16,
  SPEC-17): it reads `specs/**/*.md` and nothing else, so it runs in
  `mix test` and `mix precommit`. One statement per requirement, rationale
  inside one, required behaviour under `Out of scope` and whether a stored shape
  needs migration are review rules, not lint failures (SPEC-18).

## Index

| Spec | Prefix | Summary |
| --- | --- | --- |
| [Pipeline](pipeline.md) | `PIPE` | One process per call, one per utterance; the stages stream, the reply is cut into clauses, and everything is cancellable |
| [Latency budget](latency.md) | `LAT` | The numbers the audio path is held to: under ~1500 ms to first audio, under ~150 ms to go quiet on barge-in, and a harness that fails the suite when they are missed |
| [Turn taking](turn-taking.md) | `TURN` | Idle, listening, thinking, speaking; voice-activity detection, barge-in, and what an interrupted reply leaves in the transcript |
| [Transport](transport.md) | `XPORT` | One WebSocket per call: binary PCM16 16 kHz mono both ways, JSON control frames, echo cancellation in the browser |
| [Call log](call-log.md) | `LOG` | What a call says it did while it does it: every pipeline event as a line on the control channel, shown beside the transcript so a strange call can be read |
| [Stage lab](lab.md) | `LAB` | One page per stage and per adjacent pair, on the same socket and the same call process, so a silent failure can be traced to the stage that caused it, a trace of a whole call event by event, and the audio each request was given, playable |
| [Providers](providers.md) | `PROV` | STT, LLM and TTS as streaming, cancellable behaviours, so a vendor is configuration and never a dependency of the pipeline |
| [A call's voice, switched](voice-switch.md) | `VOICE` | A running call is pointed at another synthesis vendor, model or voice — by a tool the model calls, and one that says what it may choose — so its next clause is spoken by that one, and a voice it cannot speak with is a message rather than a call that lost its voice |
| [A call's hearing, switched](hearing.md) | `HEAR` | A running call is pointed at another speech-to-text provider and model — by a tool the model calls — so its next utterance is transcribed by that one, and the partials the page shows are the new provider's |
| [Piper, a local voice](piper.md) | `PIPER` | Synthesis from a Piper service on this machine: no vendor, no key, one clause per request |
| [A local speech service](sherpa.md) | `SHERPA` | sherpa-onnx on this machine: parakeet for speech to text, piper voices for synthesis and silero for voice activity, each a provider a stage can be pointed at |
| [Sessions](session.md) | `SESS` | One durable conversation and the calls made in it: supervised and registered by id, gone when they crash rather than resurrected without a client, and continued from the main page |
| [Tools and capabilities](tools.md) | `TOOL` | The agent's tools, scoped by a capability grant fixed at call start; deadlined, jailed, logged, and never approved mid-sentence |
| [Asynchronous conversation](async-conversation.md) | `ASYNC` | A tool that works in the background: its result belongs to the call, not the turn, and is spoken only when the call is free and the user has not asked for quiet — silence mode being a hard block on speech the call enforces |
| [One orchestrator decides what is presented](orchestrator.md) | `ORC` | When the call is free and a result or event is pending, one request to the call's model decides which of them is said now — one, several as one turn, or none yet — and the call executes it, falling back to the oldest when the decision does not come |
| [Watching Elia's topic](monitor.md) | `MON` | A session watches the operator chat it asked: a read every couple of minutes and an update question to a quiet chat, whose news is an event the call speaks when it is free — kept for the next call when it is not |
| [Conversation view](conversation-view.md) | `VIEW` | The conversation as turns with their detail folded away under them: the model's reasoning when it gives any and the events of the call while that turn was the turn, live and read back from the session afterwards |
| [Session transcript](conversation.md) | `CONV` | Append-only NDJSON per session; the model's context is built from finals and tool events, never from partials |
| [Call recording](recording.md) | `REC` | What a call leaves on disk beside its session for later analysis: the audio it was given and produced, every event with its time and figures, and each stage's own input and output |
| [Access, keys and spend](auth.md) | `AUTH` | A user before a call, keys per user outside the repo, a concurrent-call cap and a spend cap that ends the call |
| [Test and latency harness](harness.md) | `HARNESS` | Checked-in audio fixtures, fake providers with configured delays, and the same path in a test as in production |
| [Spec hygiene](spec-hygiene.md) | `SPEC` | The rules that keep `specs/` coherent, and the lint that fails the suite on the ones a machine can decide |
| [Test traceability](test-traceability.md) | `TRACE` | Every requirement is accounted for by a test file that exists or by a `No test:` line saying why, and a lint keeps it true |
| [Operating Elia](elia.md) | `ELIA` | Two tools that take a sentence for Elia and answer with the reply of the session's operator chat — one continues the active topic and one starts a new one — with the capability grant as their authorisation and the call's task deadline as their bound |
| [Deploying the dev server](deploy.md) | `DEPLOY` | The dev server and the Piper speech service as systemd user services: the units the repository ships, the command that installs the dev server's, and what restarts them |
| [Being framed by Elia](embedding.md) | `EMBED` | Which origins may frame a page — Elia's among them — and where that list comes from |

## Plans

A plan is not a spec: it is a working document with no requirement IDs, for work
whose requirements are written later.

- [Build order](plans/build-order.md) — the phases to build the corpus in, walking skeleton first
