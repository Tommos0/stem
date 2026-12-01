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

## Looking at a lab page in a real browser

The lab's pages are the one part of the tree no test covers (`specs/lab.md`,
`No test:` for LAB-16, LAB-28, LAB-31, LAB-33 — "nothing here runs a browser"),
so a change to `assets/js/` is unchecked until someone opens the page. Twice now
the only bug was one a browser shows and `mix test` cannot: a handler that never
ran, and (this one) a helper `lab-trace.js` defined but never exported.

A headless Chromium can stand in, and it is worth doing before saying a lab
change is done. `playwright` is installed at `~/.local/lib/node_modules` and
`chromium` at `/usr/bin/chromium` — both outside the jail, and a browser has to
reach the server's loopback, so the command runs with `jail: false`:

    node /home/ai/stem/tmp/lab_check.js   # throwaway, not committed

- `--use-fake-ui-for-media-stream` grants the microphone without a click on a
  dialog, `--autoplay-policy=no-user-gesture-required` lets the reply play, and
  `--use-file-for-fake-audio-capture=<a 16-bit WAV>` feeds a *microphone* real
  speech instead of Chromium's beep. Give the WAV a leading and trailing silence
  and it loops: the silence is what ends the utterance, and with enough of it
  after the speech the reply is not cut off by the next loop's barge-in.
- Without the flag, the fake device's beep does not cross the detector's
  threshold: frames arrive and the level bar moves, but no utterance is ever
  detected, which looks like a broken capture and is not.
- Listen for `pageerror`, not only for what the page shows: this bug's whole
  trace was one `TypeError` on a `page.on("pageerror")` and a pane that rendered
  anyway. Read the log pane, the trace's entry count, and whether the `<audio>`
  element's `currentTime` is moving — a page whose audio never plays looks
  exactly like one whose audio plays to a sink nobody hears.
