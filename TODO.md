# TODO

Open decisions and work not yet done. Requirement IDs are the specs' (`specs/`);
`specs/plans/build-order.md` is the order the phases are built in.

Settled, and written down in the specs rather than here: a stage's budget is the
share its own provider declares (`specs/latency.md`, LAT-9), a lab page's call
runs the machine's `:voice` settings (`specs/lab.md`, LAB-34), and
`:clause_max_chars` stays at 80.

## Decide — needs the user

- [ ] **The reply's audio frames go out at the frame interval, not all at once**
      — a deliberate deviation from the reply-loop brief. `assets/js/voice.js`
      stops playback when the call leaves `:speaking`, so writing a whole clause
      to the socket at once would truncate its last clause and let the tail play
      over a barge-in. If immediate writing is wanted, the page's playback has
      to change with it.
- [ ] **LAT-1 (1500 ms to first audio at p95) is undemonstrated, and the shipped
      default does not meet it at p95** — decided: keep the number and accept the
      miss rather than write the number up. `specs/latency.md` carries the
      arithmetic (1502–2018 ms for a one-second utterance with the local voice
      and a slow model) and what would close it: the recogniser's final off the
      critical path, a turn started on a partial (PIPE-5, PROV-11). Phase 6
      measures the pipeline with the shipped configuration's delays, so the suite
      says what the path costs and not what a vendor got that afternoon.

## Phase 6 — the latency harness (`specs/harness.md`, LAT-6)

- [ ] HARNESS-4, HARNESS-5: the harness drives the production pipeline against
      fake providers replaying checked-in fixtures, under `mix test`, with no
      network and no key. `test/support/fixtures.ex` exists; the fake providers
      with configured delays and the latency assertions do not.
- [ ] LAT-1 to LAT-8 carry `No test:` lines until it does.
      `:first_audio_p95_ms`, `:barge_in_silence_ms`, `:clause_gap_ms` and
      `:tool_filler_after_ms` are configured for it.

## Phase 5 — the tool loop

- [ ] `Pipeline.tool_result/3` (`lib/voice_assistant/pipeline.ex`) appends a
      tool's result to the turn's messages, after the assistant message that
      carries the call the model asked for. `Utterance` already handles
      `{:tool_call, call}`: it logs the call and sends the page
      `%{type: "tool", name: …, arguments: …}`. The loop that runs the tool and
      feeds its result back is not written.
- [ ] LAT-5's `:tool_filler_after_ms` is configured and unused.

## Gaps in what has landed

- [ ] PIPE-2: nothing asserts the utterance subtree's shutdown as such (its
      `No test:` line in `specs/pipeline.md`), alongside LAT-2's barge-in.
- [ ] PIPE-5: a generation is started on the final transcript only. Starting one
      on a partial needs PROV-11.
