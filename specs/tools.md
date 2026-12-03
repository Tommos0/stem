# Tools and capabilities

Status: Draft

An assistant that can only talk is a demo; the useful thing is that it can do
something. It is also where the guardrail Elia relies on — ask the user before
each call and wait for a click — does not survive contact with speech. You
cannot ask someone to approve a tool call mid-sentence, so this spec moves the
authorisation earlier and makes it coarser: the user grants a *capability* once,
in the UI, and the tools that capability covers are the tools the model is
offered for the whole call. That is a real trade, and worth naming: a granted
capability is executed without asking, so a capability should be as narrow as
the task. Tool calls are deadlined and logged, and the ones that touch the OS
run in a jail below the server's own priority, as Elia's do.

## Requirements

- **TOOL-1** A tool declares the capability it needs, and the model is offered
  only the tools whose capability the user has granted.
- **TOOL-2** The tools offered to the model are fixed when the call starts; a
  grant changed during a call takes effect at the next one.
- **TOOL-3** A request for a tool that was not offered is answered as
  unavailable, without executing it.
- **TOOL-4** There is no per-call approval on the audio path: the capability
  grant is the authorisation.
- **TOOL-5** Every tool call has a deadline; on expiry the model is told the tool
  timed out, and the assistant says so in speech.
- **TOOL-6** A tool that touches the operating system runs in a jail and below
  the server's own CPU and I/O priority.
- **TOOL-7** Every tool call and its result are written to the call's transcript
  with the time it took.
- **TOOL-8** A tool's output given to the model is truncated to a configured
  size, and the truncation is stated in the text the model receives.
- **TOOL-9** The deadline of TOOL-5 bounds a tool that answers inside the turn;
  an asynchronous tool is not bounded by it but by the call's task deadline
  (`specs/async-conversation.md`, ASYNC-14).

## Terms

- **Capability** — a named permission, such as `calendar:read`, that a user
  grants once and that covers one or more tools.

## Configuration

- `:tool_timeout_ms` — the deadline of TOOL-5
- `:tool_output_limit` — the truncation of TOOL-8
- `:task_timeout_ms` — the deadline of an asynchronous tool (TOOL-9, ASYNC-14)

## Out of scope

- Per-call or per-invocation approval, which is Elia's model and does not fit a
  spoken turn.
- A confident answer to "which capabilities are safe to grant": phase 8 of the
  build order (`specs/plans/build-order.md`) settles it with a spec before the
  second tool that writes anything.
- Tools that act after the call has ended (scheduled jobs, reminders delivered
  later).

## Implementation

- `lib/voice_assistant/tools.ex` — the tools a call offers and the grant that
  decides which (TOOL-1, TOOL-2, TOOL-3)
- `lib/voice_assistant/tools/clock.ex` — the first tool: it reads the time and
  touches nothing outside the process (TOOL-1)
- `lib/voice_assistant/pipeline.ex` — the tool loop, its deadline, and what the
  model is told when one expires or when a result is too long (TOOL-5, TOOL-8)

## Tests

    - `test/voice_assistant/tools_test.exs` (TOOL-1, TOOL-2, TOOL-3, TOOL-5, TOOL-8) — the tools offered to the model are the ones the call's grant covers and no others, the offer is the same for the whole call, a request for a tool that was not offered is answered as unavailable without running it, a tool that runs past its deadline is answered as a timeout, and a tool's output is truncated to the configured size with the truncation stated in what the model receives.
    - `test/voice_assistant/call_test.exs` (TOOL-5) — a tool call that times out is answered to the model as a timeout, the assistant says so in speech, and the turn still ends with a reply.
- `test/voice_assistant/async_test.exs` (TOOL-9) — an asynchronous tool that runs past `:tool_timeout_ms` is not cut off by it, and answers later.
- No test: TOOL-4 — that there is no per-call approval is an absence: there is no approval step to assert, and the grant that replaces it is what TOOL-1 to TOOL-3 will cover.
- No test: TOOL-6 — the jail and the lower priority for a tool that touches the operating system are phase 8 (`specs/plans/build-order.md`), and the first tool touches nothing.
- No test: TOOL-7 — writing a tool call and its result to the call's transcript is the transcript, which is phase 7 (`specs/conversation.md`, CONV-2).
