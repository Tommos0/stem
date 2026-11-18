# Testing notes

How to test the audio path without a network, a key or a browser — and why the
latency harness is part of the design rather than an afterthought
(`specs/harness.md`).

## Ground rules

- No test touches the network and none needs a key. A vendor adapter is tested
  against an in-process `Plug` through its `plug:` option; a stage in the
  pipeline is a fake replaying a fixture.
- A test that measures time asserts against fixtures with configured delays
  (`HARNESS-3`), never against a real provider. Otherwise the assertion belongs
  to someone else's network.
- `mix precommit` is the gate: compile with warnings as errors, format, test.
  The latency thresholds are part of the suite (`LAT-7`), not a separate script.

## Fixtures

`test/fixtures/` holds one directory per case: the input clip (PCM16 16 kHz
mono, so nothing has to decode it) and a `.json` of what the stages must yield
for it — the final transcript, the reply the fake model returns, the clause
boundaries. A fixture is added when a behaviour is; a vendor payload recorded
once for `HARNESS-7` lives beside the adapter's test.

## Processes

- `start_supervised!/1` for anything started in a test, always, so a failure
  cleans up.
- No `Process.sleep/1` and no `Process.alive?/1`. To wait for a process to
  finish, monitor it and `assert_receive {:DOWN, ^ref, :process, ^pid, _}`. To
  wait for it to have handled prior messages, `_ = :sys.get_state(pid)`.
- Audio arrives as messages: `assert_receive {:audio, frame}` with a timeout is
  the natural way to test the outbound path, and it doubles as the `LAT-1`
  measurement when the test stamps the start.
- Cancellation is tested by its consequence, not its message: shut the utterance
  supervisor down and assert both that no further audio arrives and that the
  provider's stream was closed.

## The two lints

`test/voice_assistant/spec_hygiene_test.exs` (SPEC) and
`test/voice_assistant/spec_tests_test.exs` (TRACE) read `specs/**/*.md` and the
test paths it names, and nothing else. They run in the ordinary suite. When one
fails, the fix is in the spec or in the `## Tests` section — an ID that two
requirements claim, a file that no longer exists, a requirement with neither a
test nor a `No test:` line.

## Instruments

- Time to first audio per utterance, written by the pipeline's own stamps
  (`PIPE-8`), is what the harness reads. Do not measure it from outside the
  pipeline — the thing being measured is the pipeline.
- `:telemetry` spans per stage are the second instrument, for finding *which*
  stage ate the budget once the total is known.
