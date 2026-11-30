# Deploying the dev server

Status: Implemented

Until this change the dev server was run by hand: `mix phx.server` in a terminal,
which stopped when the terminal did, and nothing restarted it when the VM died —
so a server that fell over at two in the morning was found by a page that would
not load, and whoever found it described the command line again from memory. This spec
makes running it the machine's own systemd *user* manager's job: the repository
ships the unit and the one command that installs it, so a checkout can be served
without root and without a system-wide unit. What the server *is* is not this
spec's subject: it is the same `mix phx.server` the README documents, in `dev`.

## Requirements

- **DEPLOY-1** The repository ships a systemd user unit for the dev server at
  `deploy/stem.service`.
- **DEPLOY-2** The unit runs the server with `mix phx.server` in the project
  root, and the shipped file names that root with the placeholder
  `@PROJECT_ROOT@` rather than one checkout's absolute path.
- **DEPLOY-3** The unit is installed for `default.target` and runs in the user
  manager, so no system-wide unit and no root are needed.
- **DEPLOY-4** The unit restarts the server when it exits with a failure, after
  a delay, and leaves it stopped after a deliberate stop.
- **DEPLOY-5** The unit takes the server's environment from the project's `.env`
  through `EnvironmentFile`, the file may be missing, and the shipped unit holds
  no key.
- **DEPLOY-6** `deploy/install-service` writes the unit into the user manager's
  own unit directory with the project root substituted, reloads the manager, and
  enables and starts the service.
- **DEPLOY-7** The README's run section says how to install the service and how
  to read what it has been saying.

## Implementation

- `deploy/stem.service` — the unit (DEPLOY-1 to DEPLOY-5)
- `deploy/install-service` — the installer (DEPLOY-6)
- `README.md` — installing it, and reading its log (DEPLOY-7)

## Tests

- `test/voice_assistant/deploy_test.exs` (DEPLOY-1, DEPLOY-2, DEPLOY-3, DEPLOY-4, DEPLOY-5) — reads the shipped unit and asserts the shape the requirements name.
- No test: DEPLOY-6 — running the installer goes through the live user manager, so it is a review rule; the test above covers the file it installs.
- No test: DEPLOY-7 — whether a README says a thing well is a review rule.
