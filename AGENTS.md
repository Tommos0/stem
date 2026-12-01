# Stem — a real-time voice assistant

`stem` is a local, real-time voice assistant: speech in, speech out, over one
WebSocket per call, in Elixir/Phoenix. Its agent is an ordinary tool-calling
loop; the hard part is the audio path, and the specs exist mostly for that.

The repo is `stem`; the OTP app and module prefix are `VoiceAssistant`.

## Always

- This project is spec-driven. Before changing behaviour, update or add the spec in `specs/`. Then implement it and test each requirement you touched, citing its ID (e.g. `# TURN-3`). Never renumber or reuse a requirement ID. When you add a spec, add it to the index table in `specs/README.md`. What the corpus must hold to — one word for `Status:`, a section outside the allowed shape, an ID defined twice, a citation of an ID no spec defines — is `specs/README.md`'s rules together with `specs/spec-hygiene.md` (SPEC), and `test/voice_assistant/spec_hygiene_test.exs` fails the suite on it. Every requirement must also be accounted for by a test file that is there or by a `No test:` line in its own spec saying why (TRACE, `specs/test-traceability.md`), which `test/voice_assistant/spec_tests_test.exs` fails the suite on. Both lints exist and run in `mix test` (phase 1, `specs/plans/build-order.md`).
- After drafting or updating a spec, stop and ask the user to approve it before implementing, unless the user explicitly asked to skip the spec approval for this change. Wait for that approval before touching code or tests.
- **Latency is a requirement, not a quality goal.** A change to the audio path must not regress `LAT-1` or `LAT-2` (`specs/latency.md`); if it must, that is a spec change the user approves, made deliberately and with the measured numbers in the commit message. When you touch the pipeline, run the latency harness and say what it measured.
- **Tests never touch the network and never need a key.** A provider is exercised against an in-process `Plug` (its `plug:` option), and the whole pipeline against fake providers replaying checked-in fixtures (`specs/harness.md`, HARNESS). A test that would otherwise call Groq, OpenAI or OpenRouter is a broken test.
- **Provider keys are environment, not code.** They are read in `config/runtime.exs`, never committed, never written into the tree, never into a fixture. A missing key fails the call with a message, not a crash.
- Use the already included `Req` library for HTTP requests. **Avoid** `:httpoison`, `:tesla` and `:httpc`.
- There is no database and no Ecto. A call's transcript is an append-only file (`specs/conversation.md`, CONV).
- Read, create, edit and search files with the file tools (`read_file`, `write_file`, `edit_file`, `search_files`), never with `shell` (`cat`, `sed`, `echo >`, heredocs, or `grep` to find text). `search_files` returns each match with its surrounding lines, so one call replaces `grep` plus the `read_file` that followed it. Use `shell` only to run programs such as `mix` and `git`.
- Never prefix a shell command with `cd`. Every call already runs in the chat's working directory, each is its own `bash -c` with no state carried over, and the tool's schema has no `cwd` argument — so `cd . && …` and `cd <the project root> && …` change nothing and only add noise to the command the user has to approve. To work elsewhere in the tree, call the `cd` tool once.
- Shell commands run with `bash -c` where bash is installed, otherwise POSIX `sh -c`, so write commands that also work under `sh`: `${PIPESTATUS[0]}`, `[[ ... ]]`, arrays and `set -o pipefail` all fail where the shell is `sh`, and after a pipeline `$?` is the last command's status.
- In one step, ask for everything you already know you need: a step's calls run at the same time, so several reads, searches or shell commands in one message cost one model round trip, not several. Batch the lookups a change needs.
- Use the `mix precommit` alias when you are done with all changes and fix any pending issues. Plain `mix precommit`: no command inherits `MIX_ENV`, so the alias's `preferred_envs` applies and it runs the tests in `test`. A test run is a `shell` call — there is no `run_tests` tool — so give a suite run a longer `timeout_seconds` than the shell's default.
- Commit to git whenever you finish a feature (after `mix precommit` passes). Use a `feat: <summary>` message (or `fix:`/`docs:` etc. as appropriate), and commit only that feature's changes. Never commit a half-finished feature.
- Work out from the change itself whether it can break old data. For every change, ask what persisted data the code you touched reads and writes (call transcripts, user settings, fixtures) and whether the change alters that: a new or removed field, a different value or meaning, a renamed file or key. If it does not, say so and move on. If it does, decide which it is — the new code still reads what an older version wrote (backward compatible), or it does not and the change needs a migration (a read-time fallback, a one-off rewrite, and a test that loads a fixture written in the old shape) — and state which in the spec's `## Stored data` section or the commit message. Do not go looking through the user's data: the question is about the code's shapes, not about inspecting stored files.
- The dev server listens on **4010** (`config/dev.exs`, and the README says so);
  `PORT` overrides it. Trust the URL the server prints when it starts rather
  than a number from memory. A shell command cannot check it: a command has its
  own network view, so `curl 127.0.0.1:4010` fails even while the page the user
  is looking at is being served — read the server's own log instead, and a
  server started in a jailed terminal is reachable by the browser just as one
  started outside it is.
- The dev server runs as the user's own systemd unit, **`stem.service`**
  (`deploy/stem.service`, installed by `deploy/install-service`): restart it
  with `systemctl --user restart stem` and read what it says with
  `journalctl --user -u stem`. Never start `mix phx.server` ad hoc instead — a
  hand-started server takes port 4010 from the unit and dies with the chat that
  started it, and the unit is what the user watches.
- When the user states a standing preference, rule or workflow ("whenever you…", "always…", "never…", "from now on…"), record it in this file in the same turn, as a bullet under "Always" (or in the matching `docs/agents/` file if it is topic-specific, then say so here). Don't just acknowledge it verbally. Then tell the user which file and line you updated.

## Read before you…

This file is injected into the system prompt. The files below are not, so open the ones your change matches — only those, and in one step (several `read_file` calls in one message). Read less: locate with a targeted `search_files` or `list_files` first, then read the range you need, and read the spec that owns the behaviour rather than every spec that mentions it.

| Task | Read |
| --- | --- |
| Edit `lib/`, `config/`, `test/`, `mix.exs` or `assets/` | `docs/agents/elixir.md` |
| Touch LiveViews, HEEx templates, the router or forms | `docs/agents/elixir.md`, the Phoenix and HEEx sections |
| Touch the audio path: VAD, STT, TTS, the socket, barge-in | `docs/agents/voice.md`, then `specs/pipeline.md` and `specs/turn-taking.md` |
| Write or change tests, or the latency harness | `docs/agents/testing.md` |
| Add or change a feature | `specs/README.md`, then the relevant spec |

## Working on the code

The server runs from this folder, and this folder stays as it was given to you:
a chat does not edit it. Before a change, give yourself a git worktree of it and
work in that — so nothing half-done is in the tree that runs, and two chats
never have to share the one branch this folder has checked out:

```sh
mkdir -p tmp/worktrees
git worktree add -b "chat/$ELIA_CHAT_ID" "tmp/worktrees/$ELIA_CHAT_ID" master
for d in deps _build; do [ -d "$d" ] && cp -a "$d" "tmp/worktrees/$ELIA_CHAT_ID/"; done
cd "tmp/worktrees/$ELIA_CHAT_ID"   # what a command's paths resolve against follows `cd` too
```

`$ELIA_CHAT_ID` is this chat's id, which every shell call is given; `tmp/` is
gitignored, so the worktree is never committed. The `deps` and `_build` copies
are what make its first compile warm instead of fetching and building every
dependency from nothing, and a copy this folder does not have is skipped. Edit,
compile, `mix precommit` and commit in there — and a preview of it shows that
code, not the running tree's. If the worktree cannot be made — the folder is not
a git repository, a copy fails for want of space — say so and ask the user
rather than falling back to editing this folder.

When the change is done and `mix precommit` passes, commit it and merge your
branch into the trunk yourself, fast-forward only: `git push . HEAD:master` from
the worktree, or, where this folder has `master` checked out for you,
`git merge --ff-only chat/$ELIA_CHAT_ID` run here. Then restart the server
(`systemctl --user restart stem`) so it runs the new code — there is no deploy
button and nothing reloads code on its own — and remove the worktree and its
branch (`git worktree remove tmp/worktrees/$ELIA_CHAT_ID`,
`git branch -d chat/$ELIA_CHAT_ID`), so a finished chat leaves neither behind.
A branch that has not been merged is
not finished work.

## Where things are

- `specs/` — the behaviour, as requirements with stable IDs. `specs/README.md` is the index and the workflow; `specs/plans/build-order.md` is the order to build it in.
- `docs/agents/` — topic notes for editing the code (Elixir/Phoenix, voice, testing).
- `lib/voice_assistant/` — domain: the pipeline, the providers, the call process.
- `lib/voice_assistant_web/` — the socket, the controllers, the LiveView pages.
