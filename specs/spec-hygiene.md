# Spec hygiene

Status: Implemented

The corpus is only a source of truth if it is coherent: an ID that names two
requirements makes every citation of it ambiguous, a `Status:` line that says
"mostly done" cannot be read by anything, and a requirement that is really a
paragraph of rationale cannot be tested. The rules below are the ones that keep
it coherent, and the point of writing them as a spec is that a lint can fail the
suite on the ones a machine can decide — so a violation is a test failure in the
change that introduces it, not a review comment that arrives later. The rest are
review rules, and are named as such.

## Requirements

- **SPEC-1** A spec has the prefix its index row gives it, and a requirement's
  ID is that prefix, a hyphen, and a number.
- **SPEC-2** An ID names exactly one requirement.
- **SPEC-3** An ID is never renumbered or reused, and a requirement added later
  takes the next unused number of its prefix.
- **SPEC-4** Retiring a requirement keeps its number, and that number is never
  used again.
- **SPEC-5** A retired requirement stays where it is, struck through with `~~`,
  keeps its ID, and says why in the same entry after `Retired:`, `Removed:` or
  `Superseded by`; a spec whose requirements are all retired says
  `Status: Retired`.
- **SPEC-6** The `Status:` line is exactly one of `Implemented`, `Draft`,
  `Planned` or `Retired` and holds nothing else; what the status needs to explain
  goes on the lines below it.
- **SPEC-7** A spec whose requirements are all retired says so in its index row.
- **SPEC-8** Every file in `specs/` other than `specs/README.md`, and every file
  in `specs/plans/`, is listed in `specs/README.md`: a spec as a table row with
  its prefix, a plan under `## Plans`.
- **SPEC-9** A spec's index row names the prefix its requirement IDs use, and
  its link resolves to the file.
- **SPEC-10** A spec is a title, a `Status:` line, a paragraph saying what the
  feature is and why, and `## Requirements`; the only other sections it holds
  are `Configuration`, `Terms`, `Out of scope`, `Stored data`, `Implementation`
  and `Tests`, and subheadings inside those are free.
- **SPEC-11** A change that alters a shape outliving the process says in
  `## Stored data` whether the new code still reads what an older version wrote,
  or needs a migration.
- **SPEC-12** A requirement is one testable statement of behaviour, in the
  present tense.
- **SPEC-13** A requirement holds only that statement: rationale, history,
  incidents, line numbers, chat ids and measured timings belong in the intro, in
  a section's prose, in a doc or in the commit.
- **SPEC-14** `Out of scope` lists what is deliberately not required, and
  defines no requirement.
- **SPEC-15** A cited `PREFIX-n` is one some spec defines — a retired
  requirement counts as defined — or a bare prefix, or a range within one prefix;
  it never names a different requirement than the one meant.
- **SPEC-16** `test/voice_assistant/spec_hygiene_test.exs` fails the suite on
  each violation of SPEC-1 to SPEC-10 and SPEC-12 to SPEC-15 that the text can
  decide, naming the spec file, the requirement ID and the line.
- **SPEC-17** The lint reads `specs/**/*.md` and nothing else, so it runs in
  `mix test` and `mix precommit` with no app, no browser, no network and no live
  workspace.
- **SPEC-18** One statement per requirement, rationale inside one, required
  behaviour written under `Out of scope`, and whether a stored shape needs a
  migration are review rules, not lint failures.

## Implementation

- `test/support/spec_lint.ex` — `hygiene/1`: every rule a machine can decide,
  over the corpus (SPEC-16, SPEC-17)
- `test/voice_assistant/spec_hygiene_test.exs` — a fixture per failure mode, and
  one test that runs the lint against the real `specs/`

## Tests

- `test/voice_assistant/spec_hygiene_test.exs` (SPEC-1, SPEC-2, SPEC-3, SPEC-4, SPEC-5, SPEC-6, SPEC-7, SPEC-8, SPEC-9, SPEC-10, SPEC-14, SPEC-15, SPEC-16, SPEC-17) — a fixture per failure mode, and one test that runs the lint against the real `specs/`.
- No test: SPEC-11 — whether a stored shape needs a migration is a review rule.
- No test: SPEC-12, SPEC-13, SPEC-18 — one statement per requirement, rationale kept out of one, and which rules are review rules, are review rules themselves.
