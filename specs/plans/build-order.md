# Build order

A plan, not a spec: no requirement IDs, and nothing here is required behaviour.
The specs say what the thing does; this says what to build first so that each
phase is testable on its own.

The order is chosen so that the riskiest thing — the latency budget — is
measurable before the features that depend on it exist. Phase 2 speaks your own
words back to you with no model in the loop; if that is not fast enough, no
amount of later work fixes it.

## 1. Skeleton, lints and fixtures — done

- `mix phx.new` at the repo root, app `voice_assistant`
- The two spec lints ported from Elia (`spec_hygiene_test.exs`,
  `spec_tests_test.exs`, `test/support/spec_lint.ex`), reading this corpus
- `test/support/fixtures.ex` and the first audio fixtures: a clip of speech and
  the transcript expected of it (`HARNESS-1`)
- `mix precommit` green with no application code

Done when: the lints run against `specs/` and pass, and the corpus is honest
about what is untested.

## 2. Transport, VAD and the state machine — done

- The WebSocket (`XPORT`), binary frames both ways
- Server-side VAD and the four states (`TURN-1` to `TURN-4`)
- An echo provider pair: STT and TTS faked by handing the inbound audio straight
  to the outbound stream, so a loopback works with no vendor
- The timing stamps (`PIPE-8`) and the first latency measurement

Done when: you can speak into the browser and hear yourself, the state
transitions are visible on the page, and the loopback latency is written down.

Measured: 15 ms from the end of speech to the first echoed audio frame, with a
WebSocket client speaking loud-then-silent PCM16 at the running server on
`/call`; 59 frames (37,760 bytes, about 1.2 s) came back, which is the buffered
utterance including its silence window. No vendor is in that number, so it is
the floor the real stages get measured against, not a `LAT-1` result. The
browser's own microphone path has not been exercised by a machine yet.

## 3. Real speech to text, streaming — done

- The `STT` behaviour (`PROV-3`), the Groq provider, partial and final events
- The provider's request building tested against an in-process `Plug`
  (`HARNESS-6`)

Done when: a partial transcript appears while you are still speaking.

Measured: `test/voice_assistant/call_test.exs` shows the hypothesis arriving at
the socket while the audio is still coming in, and the final when the speech
ends, with the provider faked; `test/voice_assistant/speech/stt/groq_test.exs`
shows what Groq is sent and what is parsed back out of its answer, against an
in-process `Plug`. The audio path itself is unchanged: a stage runs in its own
process, so the echo loopback floor still measures 3 ms from the end of speech
to the first outbound frame (the phase 2 fix measured 4 ms the same way, in
process; phase 2's 15 ms was the same floor over a WebSocket client). Speech to
text against Groq has not been exercised end to end: the running server has no
`GROQ_API_KEY`, so a call reports that the stage has no key and the loopback
answers as before.

## 4. The model, streaming, with tools — done

- The `LLM` behaviour (`PROV-4`), OpenRouter provider, text deltas
- The `TTS` behaviour (`PROV-5`), Groq's speech endpoint, resampled to the
  transport's rate
- Clause cutting (`PIPE-4`) and TTS per clause
- One tool with a capability grant (`TOOL-1` to `TOOL-5`) — the clock
- The stage lab, six pages running one stage or a pair each (`LAB-1` to `LAB-10`)

Done when: a reply starts being spoken before the model has finished writing it.

Measured: `test/voice_assistant/call_test.exs` has the first clause's audio at the
socket while the model is still writing the reply, with the vendors faked. A live
call — OpenRouter's `gpt-4o-mini`, Groq's `canopylabs/orpheus-v1-english` — put
the first audio **1689 ms after the model's request**: 877 ms to the model's
first token, 74 ms to the first 30-character clause, ~740 ms for Groq to
synthesize it (~2.7x faster than playback). So **LAT-1's 800 ms was not met on a
live call**; its budget is asserted over fixtures and the harness that does it is
phase 6, so the requirement is neither demonstrated nor refuted here, and the
figure above is what a real call costs. `dev/probe_reply.exs` reproduces it (a developer tool and not a test: it
uses the network and the keys), and
the model's first token and one clause's synthesis are what the first audio is
made of — not the clause length alone.

Re-measured after synthesis began streaming its audio as the vendor writes it
(`PROV-12`): the same probe and vendors put the first audio at **1089 to 1410 ms
after the model's request** over clause lengths of 30 to 100 characters, of
which 760 to 960 ms is the model's first token and 251 to 287 ms the first frame
of the clause's audio — where the whole clause used to be synthesized before
that frame (the ~740 ms above). `LAT-1` is therefore **1500 ms**, sized on what
the path measures rather than on what would be pleasant, and the three per-stage
budgets (450/750/300) are that divided between the stages, with a real call
overrunning the model's.

## 5. Barge-in, end to end

- Cancellation is a subtree shutdown (`PIPE-2`, `PIPE-6`, `TURN-4`, `TURN-5`)
- What an interrupted reply leaves behind (`TURN-6`, `TURN-7`)
- `LAT-2` asserted by the harness

Done when: talking over the assistant stops it inside 150 ms, every time, and
the transcript says what was and was not spoken.

Landed: cancellation is a shutdown of the utterance's subtree, and the test says
so (`PIPE-2`, `test/voice_assistant/call_test.exs`) — the utterance, the model's
and synthesis's streams under it and the vendor request in flight all end with
the barge-in. Still open here: what an interrupted reply leaves behind waits for
the transcript (`TURN-6`, `TURN-7`, phase 7), and `LAT-2` is what the harness of
phase 6 measures.

## 6. The latency harness as a gate

- Fake providers with configured delays (`HARNESS-2`, `HARNESS-3`), carrying the
  delays the shipped configuration measures — ~0.9 s to the model's first token,
  ~0.55 s for a local voice's first clause, ~215 ms per second of speech for the
  recogniser's final (`PROV-15`) — so what the budget holds is the pipeline's own
  millimetres rather than the vendors'
- `LAT-1` to `LAT-3` asserted, and failing the suite (`LAT-6`, `LAT-7`)

Done when: a change that adds 300 ms to the pipeline fails `mix precommit`.

## 7. Transcript, access and spend

- The append-only log (`CONV`), the model's context built from it (`CONV-4`)
- Users, per-user keys, the concurrent-call cap, the spend cap (`AUTH`)
- A page listing past calls, reading a log back (`CONV-7`)

## 8. More tools, and the uneasy part

- More capabilities, and the jail for the ones that touch the OS (`TOOL-6`)
- The question the specs leave open: which tools are worth granting to a voice
  assistant at all, where a mistake is spoken rather than clicked. Settle it
  with a spec before building the second tool that writes anything.

## 9. A local voice — Piper — code in, unmeasured

- A synthesis provider for a Piper service on this machine (`specs/piper.md`,
  PIPER-1 to PIPER-9), and the WAV reader both HTTP synthesis providers read
  their answers with
- No key and no vendor: a call's `:tts` stage is pointed at it by configuration
  alone, and a lab page can be run on it (PROV-6, PROV-13, LAB-7)
- The README says how to run the service: `python3 -m pip install
  'piper-tts[http]'`, `python3 -m piper.download_voices <voice>`,
  `python3 -m piper.http_server -m <voice>`

Done when: a lab page speaks a clause through Piper, and the clause's synthesis
time on this machine is in the commit message (LAT-8). A voice is measured by its
first clause against LAT-1 and by its cold start, not by the silence between
clauses: a clause answered whole is written out at the playout rate, so it is
LAT-1's first audio that pays for it (`specs/latency.md`).

Not measured by the suite: the provider, the lab entry and the configuration
are in (`lib/voice_assistant/speech/tts/piper.ex`), tested against an in-process
`Plug` (PIPER-8) — which says what the code does and nothing about this machine.

Measured since, on this machine (`LAT-8`): Piper and sherpa's `nl_NL-alex-medium`
are installed and run as services of their own, and one clause through the
provider's first audio frame costs 0.17 to 0.53 s warm at 14 to 237 characters
(Piper `nl_NL-mls-medium` 0.19–0.40 / 0.54–1.15 / 1.16–1.27 s; the speech
service 0.17–0.53 / 0.40–1.00 / 1.26–1.65 s), and 1.3 to 3.1 s for the first
clause after a service starts. Measured through the production call, the longest
silence between two clauses is 25 to 35 ms for both voices at every one of those
lengths (115 ms at worst), against LAT-3's 500 ms, and a clause of a normal
length (426 to 542 ms) sits under the share the local voices declare, 600, which
is why that number is not a vendor's 300 (`LAT-9`, `docs/agents/voice.md`).

The decision that paragraph was for: **a call may speak with the local voice.**
`:tts` pointed at Piper or at the speech service is configuration (PROV-6). What
it spends is LAT-1, twice over: the first clause's synthesis, about 550 ms at
`:clause_max_chars` 80, and the cold start, 1.3 to 3.1 s for the first clause
after a service starts, which is LAT-1's whole budget. The 550 ms matters
because LAT-1's 1500 ms is not mostly spare: the silence window that ends the
utterance (`:silence_ms`, 1200) is behind the clock and not in it, 215 ms per
second of speech is the recogniser's final, and 760–960 ms is the model's first
token — so a local voice sits at the top of what is left, and with a slow model
over it: 1502 to 2018 ms for a one-second utterance (`specs/latency.md`). It is
therefore the right stage for a call whose model is fast and whose machine has
warmed its service, and the wrong one for a call that must meet LAT-1 at p95
with a slow model; a vendor's first frame is about 260 ms, and a shorter
`:clause_max_chars` buys about 150 to 350 ms of it and not the 450 to 950 ms
that is missing, so what would close it is the final's decode off the critical
path (PIPE-5, PROV-11).

Made the default since: `:stt` and `:tts` are shipped pointed at the service
(`PROV-15`), and the local voices declare `:tts_budget_ms` 600 while a vendor's
declares 300 (`LAT-9`, `specs/latency.md`). What the local voice spends is still
LAT-1's first clause, so the trade above is the one a call makes by default now
— and the shipped default does not meet LAT-1 at p95, deliberately: the number
stays and the miss is written down (`specs/latency.md`).

## Open decisions for the user

- The transport: WebSocket + PCM for v1, WebRTC later (`XPORT`, out of scope).
- Whether the app keeps the name `VoiceAssistant` in a repo called `stem`.
- Whether a wake word is wanted (an always-listening browser tab is not the same
  product as a wake word, and the specs assume the former).
