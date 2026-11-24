# Test and latency harness

Status: Draft

A voice pipeline is hard to test for the same reason it is hard to write: every
interesting behaviour is timing. So the harness is a first-class part of the
design rather than something added after the features — the fixtures and the
fake providers arrive in phase 1, before there is a pipeline to test. The
principle is that a test runs the same code as production: the real pipeline,
the real voice-activity detection, the real frame encoding, with only the three
vendors replaced by fakes that replay checked-in audio and carry configured
delays. That is what makes `specs/latency.md` (LAT) a requirement the suite can
enforce rather than a number in a document, and it is why no test needs a
network or a key.

## Requirements

- **HARNESS-1** Fixtures are checked in: for each case, an input audio clip and
  the transcript expected of it.
- **HARNESS-2** Fake speech-to-text, model and text-to-speech providers replay
  fixtures deterministically, and the same fixture always produces the same
  events in the same order.
- **HARNESS-3** Each fake provider takes a configured delay per stage, so a
  latency budget is exercised without a network.
- **HARNESS-4** The latency harness runs the production pipeline, the real
  voice-activity detection and the real frame encoding, with only the providers
  faked.
- **HARNESS-5** The harness runs under `mix test` with no network, no key and no
  browser.
- **HARNESS-6** A real provider's request building and response parsing are
  tested against an in-process `Plug` through its `plug:` option.
- **HARNESS-7** A recorded response from a real provider is replayable, so a
  parsing change is tested against a real payload and not only a hand-written
  one.

## Configuration

- `:fixture_dir` — `test/fixtures`
- `:fake_delays` — per stage, in milliseconds (HARNESS-3)

## Out of scope

- Recording a real call and replaying it end to end: the fixtures are small
  clips per case, not whole conversations.
- Measuring on a browser: the harness is server-side, and `XPORT-7`'s resampling
  is tested by its own unit.
- A performance dashboard over time; the numbers go in the commit message
  (`LAT-8`).

## Tests

- `test/voice_assistant/speech/stt/groq_test.exs` (HARNESS-6) — a real provider's request building and response parsing are exercised against an in-process `Plug`, with no network and no key.
- No test: HARNESS-1 to HARNESS-5, HARNESS-7 — the harness is itself the test infrastructure. Phase 1 built the fixture loader and the first case (`test/support/fixtures.ex`, `test/fixtures/tone-burst`); the fake providers with configured delays and the latency assertions are phase 6 (`specs/plans/build-order.md`).
