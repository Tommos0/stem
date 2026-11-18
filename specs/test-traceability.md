# Test traceability

Status: Implemented

A spec's `## Tests` section is the record of which test file covers which
requirement: it is how a chat finds the test for a behaviour it is about to
change, so the record has to be true. Left to prose it drifts — Elia's corpus had
sections naming test files with no requirement IDs at all, files cited long
after they were deleted, and requirements that nothing tested and nothing
noticed. So this spec writes down the convention and adds a lint that makes the
accounting hold. A `No test:` line is not a smell: it is the honest form of "not
written yet", which is why this corpus, which has no code, is mostly these
lines. Whether a test really covers what it claims is a review rule, and the
citation in the test is the evidence.

## Requirements

- **TRACE-1** A spec's `## Tests` section records which test files cover which
  requirements: a test file is named, and the requirement IDs it covers follow it
  in parentheses.
- **TRACE-2** Every requirement is accounted for: its ID appears in some spec's
  `## Tests` section, or on a `No test:` line in the `## Tests` section of the
  spec that defines it. Coverage may be recorded in another spec than the one
  that defines the requirement.
- **TRACE-3** A `No test:` line names the requirement IDs it exempts before an em
  dash and says after it why they are not tested, and it is a line that starts
  with `No test:` after an optional `- `.
- **TRACE-4** A `No test:` line names only requirements that the spec holding it
  defines.
- **TRACE-5** A retired requirement is exempt: nothing tests it, and no
  `No test:` line is needed for it.
- **TRACE-6** Every path a `## Tests` section names that starts with `test/`
  exists in the tree.
- **TRACE-7** The traceability lint fails on each violation of TRACE-2 to
  TRACE-6 that the text can decide, naming the spec file, the requirement ID and
  the line.
- **TRACE-8** The lint decides from the tree and nothing else — no app, no
  browser, no network, no live workspace — so it runs in `mix test` and
  `mix precommit` like any other test.
- **TRACE-9** Whether a test covers the requirement it claims, and whether a
  section attributes an ID to the right file, are review rules: the citation in
  the test is the evidence, and the lint checks the accounting, not the quality.

## Implementation

- `test/support/spec_lint.ex` — `traceability/1`: one reader of the corpus,
  shared with the SPEC lint
- `test/voice_assistant/spec_tests_test.exs` — a fixture per failure mode and one
  test against the real `specs/`

## Out of scope

- Whether a test's citation is the right one, or a test covers a requirement
  well: TRACE-9 leaves that to review.
- The plans in `specs/plans/`, which have no requirement IDs.
- Requiring a `## Tests` section to consist only of bullets, or a named file to
  be a `_test.exs`: a section may name a helper under `test/support/`.
- Linting `AGENTS.md`, `docs/` or a test file's own citations.

## Tests

- `test/voice_assistant/spec_tests_test.exs` (TRACE-1, TRACE-2, TRACE-3, TRACE-4, TRACE-5, TRACE-6, TRACE-7, TRACE-8) — a fixture per failure mode, a range that accounts for every ID in it, a retired requirement that needs none, and one test that runs the lint against the real `specs/`.
- No test: TRACE-9 — whether a test covers what it claims is what a reviewer reads the citations for.
