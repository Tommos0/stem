# Asynchronous conversations: decisions and open questions

What was decided while implementing phases 2 and 4 of
`docs/research/ontwerp-asynchrone-gesprekken.md` (`specs/async-conversation.md`,
ASYNC), with no one to ask. Each entry: the question, the answer chosen, and
what the other answer would have cost.

## Implemented since

- **Phase 1 — one orchestrator LLM.** No longer out of scope:
  `specs/orchestrator.md` (ORC-1 to ORC-12, Implemented). When the call is free
  and a result or watch event is pending, the call asks its own model one short
  request — a bounded snapshot of what is pending and the call's situation, no
  tools — in a process of its own, cancelled the moment the call is busy, and
  executes the answer: one pending thing, several in one turn, or nothing yet.
  An answer that does not come within `:orchestrator_timeout_ms`, cannot be
  read, or names an id it was not shown, and a request that fails, fall back to
  the fixed policy `maybe_present/1` used to be — the oldest event, else the
  oldest result, in a turn of its own (ORC-9). ASYNC-6 and MON-10 now defer to
  it. A decision of nothing yet waits for the next opportunity — the call
  becoming free again, or something new pending — or for the user's next turn;
  nothing re-asks on a timer.

## Out of scope, left for later phases

- **Phase 3 — agents ask questions** (`AgentNeedsInput`). A task can only answer,
  fail or time out; Elia's "I am waiting for you" comes back as an answer text,
  and the user replies by calling `ask_elia` again.
- **Phase 5 — topics, conversation stack, interaction queue, task registry.**
  Tasks are a map on the call; nothing lets the model list or query them.
- **Phase 6 — LLM-directed priority, deferral, combining, beyond one
  decision.** Each opportunity's decision chooses which pending things are said
  now and may combine several in one turn (phase 1, above); deferring a result
  across opportunities or to a time of the model's choosing, recognising and
  resuming topics, and speaking with nothing pending are still out
  (`specs/orchestrator.md`, Out of scope).
- Silence kinds beyond on/off (`listening_only`, `paused`, `do_not_disturb`), and
  "only interrupt me when it is urgent".
- Stopping or querying a running task; a task survives only as long as its call.

## Decisions

1. **Where does a background task run?** Under the call's own
   `DynamicSupervisor` (`state.sup`), beside the utterances but not under one.
   *Other answer:* a separate `Task.Supervisor` per call or an application-wide
   one — one more process to start and stop per call, and with an app-wide one
   the call's end would have to stop its tasks by hand rather than by structure.

2. **Does a task outlive its call?** No: the call's end stops it (ASYNC-3).
   *Other answer:* tasks owned by the session, presented in the next call —
   needs a process per session and a way to present results with no call open
   (phase 5 material).

3. **How is a result handed to the model?** As its own `user` message, worded
   "The background task <tool> with <arguments> answered: <text>", between the
   history and the turn's transcript (`Pipeline.messages/3`, `:results`). For a
   turn started for a result, the result *is* the transcript.
   *Other answer:* a `tool` message answering the original tool call id — most
   vendors require a tool message to follow its call immediately, which the
   started-answer already did, so a second one would be rejected.

4. **How is a result stored?** As a `final` line with `input: "task"`, `name`,
   `outcome` and `id`, written when it arrives (ASYNC-5, CONV-12). In memory it
   joins the lines of the turn that takes it, so the next turn's history matches
   what the model was handed; read back from the file it stays where it arrived
   (`Pipeline.history/1` does not let a task final start a turn when one is
   open). *Other answer:* a new kind (`task_result`) — every reader would have to
   learn it, and a reader that predates it would drop the result from context.

5. **One result per turn, or all of them?** A turn started *for* results takes
   the oldest one; a user's turn takes all that are pending. *Other answer:* one
   turn for everything pending — fewer turns, but the transcript of a result
   turn would no longer be one result (ASYNC-6 as written).
   *Since phase 1:* the orchestrator's decision may present several in one
   turn (ORC-5); one per turn, oldest first, is now its fallback (ORC-9).

6. **Does a silenced turn still ask the model?** Yes. "Wees stil en vraag Elia
   …" still reaches Elia; the reply's text is written, its audio is not. And a
   silenced turn takes no pending results, so they wait for a turn the user
   hears (ASYNC-7 says "with silence mode off"). *Other answer:* cancel the turn
   on a quiet phrase — cheaper, but loses whatever else was asked in the same
   sentence.

7. **Do silenced reply clauses go in the transcript?** Yes, as `reply` lines,
   like any clause; nothing marks them as unheard. *Other answer:* mark them
   (`spoken: false`) or leave them out — a transcript shape change of its own;
   noted for when it matters.

8. **Where is the audio gate?** Twice: the call drops every `utterance_audio`
   frame while silent (the hard block, on the one path to the socket), and the
   utterance is told `quiet/1` so it stops synthesizing and drops its queue
   (no vendor bill for audio nobody hears). The page is sent `interrupted` with
   reason `quiet` so it drops what it already queued (XPORT-10).

9. **Quiet phrase matching.** Whole words, case-insensitive, anywhere in the
   text (spoken final or typed message); the configured list includes bare
   "stil" and "quiet". *Cost:* "is it quiet there?" or "ik zit hier stil" turns
   silence on. A stricter rule (phrase must be the whole utterance, or start it)
   would miss "oké, wees nu even stil". Left as configured; tune
   `:quiet_phrases` if it misfires.

10. **Who lifts silence?** Only the user's next spoken final or typed message
    without a quiet phrase (ASYNC-11, ASYNC-12). The `quiet` tool can only turn
    it on. *Other answer:* a `speak` tool — would let an agent end the user's
    silence, which the design forbids.

11. **ELIA-6 and ELIA-7.** Retired in place: `ask_elia` declares `async?` and is
    bounded by `:task_timeout_ms` (300 s) instead of `:tool_timeout_ms`. The
    suite did not destabilise, so the fallback (a test-only async switch) was
    not needed. The "not retried" test now cites ELIA-3 (one request).

12. **Test tool.** A separate `VoiceAssistant.TestAsyncTool` (capability
    `test:task`) rather than an `:async` setting on `TestTool`: `async?/0` is a
    property of the module by design (ASYNC-1, "a tool's async declaration is
    code"), so a setting would have needed a second code path just for tests.

13. **Transcript kinds.** A task start is a `task` line (`event: "start"`), a
    silence change a `silence` line (`on`, `by`). CONV-2's list of kinds was
    extended to name them. On the page they are log lines with source `task` /
    `call` and kind `task` / `silence`; no new socket event was added, so the
    page needs no change.

14. **A result that arrives during a reply that is then silenced.** Kept
    pending; presented after silence is lifted, in the turn that lifts it.

15. **The bare words "stil" and "quiet".** Settled by the user: they stay in
    `:quiet_phrases` as configured, and the matching rule of decision 9 is left
    as it is.

## Open questions for the user

- Should a result that has waited a long time (say, through a long silence) be
  dropped or summarised rather than presented?
- Should tasks belong to the session, so a result that arrives after the call
  ended is told in the next call?
- The page shows no indicator of silence mode or of running tasks beyond log
  lines. Worth a badge?
