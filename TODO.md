# TODO

Open decisions and work not yet done. Requirement IDs are the specs' (`specs/`);
`specs/plans/build-order.md` is the order the phases are built in.

## Decide — needs the user

- [ ] **The three stage budgets have no number.** `:stt_budget_ms`,
      `:llm_budget_ms` and `:tts_budget_ms` are `nil` in `config/config.exs`, so
      LAT-4 cannot fire: a stage with no budget is not a stage over one.
      `specs/latency.md`'s `## Configuration` section says each budget is
      "configuration with the defaults above", but names no number for any of
      them — LAT-1's 800 ms is the whole path's first audio, not one stage's.
      Setting them is a spec change, made in the same change as the numbers.
- [ ] **`:clause_max_chars: 30`** (`config/config.exs`) decides LAT-1's first
      audio: clause cutting waits for a sentence end, so the cut at a long
      sentence's last comma is what starts the reply early. 30 was argued from
      the live probe in the reply-loop brief (671 ms to the first token, ~2.15 s
      and 110 characters to the first sentence end, synthesis ~4.8× faster than
      playback). The spec's rule is not in question; the length is — measure it
      live and revisit it.
- [ ] **The reply's audio frames go out at the frame interval, not all at once**
      — a deliberate deviation from the reply-loop brief. `assets/js/voice.js`
      stops playback when the call leaves `:speaking`, so writing a whole clause
      to the socket at once would truncate its last clause and let the tail play
      over a barge-in. If immediate writing is wanted, the page's playback has
      to change with it.
- [ ] **LAT-1 (800 ms to first audio) is not demonstrated**, and by the probe's
      numbers clause cutting alone does not meet it with `openai/gpt-4o-mini`.
      Nothing in this tree measured it: no test touches the network, and the
      latency harness is phase 6. Either accept the requirement's status as it
      stands, or change what the reply waits for.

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
