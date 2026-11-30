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

The same repository also ships the unit for the speech service that runs
beside the server. Piper is a program on the machine and not a library in
the app, so it is a service of its own, and the app only speaks to the
address it listens on (`specs/piper.md`, PIPER-7). Its unit is installed by
hand, from the file in the tree, with the installation's own root
substituted; the app still starts nothing and supervises nothing.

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
- **DEPLOY-8** The repository ships a systemd user unit for the Piper speech
  service at `deploy/piper.service`.
- **DEPLOY-9** The unit runs Piper's HTTP server from the installation on the
  machine, and the shipped file names that installation's root with the
  placeholder `@PIPER_HOME@` rather than one machine's absolute path.
- **DEPLOY-10** The unit serves on `127.0.0.1:5000`, the address the
  provider's own default names (PIPER-7), with the installation's voices as
  its data directory, so a request naming any installed voice is answered.
- **DEPLOY-11** The unit is installed for `default.target`, so it runs in the
  user manager and needs no root.
- **DEPLOY-12** The unit restarts the service when it exits with a failure,
  after a delay, and leaves it stopped after a deliberate stop.
- **DEPLOY-13** The README says how to install Piper on the machine, how to
  install its unit, and how to read the service's log.
- **DEPLOY-14** The repository ships a systemd user unit for the local speech
  service at `deploy/sherpa.service`.
- **DEPLOY-15** The shipped unit names the installation's root with the
  placeholder `@SHERPA_HOME@` rather than one machine's absolute path, runs the
  service from that installation's virtual environment, and serves it on
  `127.0.0.1:5001`, the address the provider's own default names (SHERPA-2).
- **DEPLOY-16** The unit is installed for `default.target`, restarts the service
  when it exits with a failure, after a delay, and leaves it stopped after a
  deliberate stop.
- **DEPLOY-17** `deploy/install-sherpa` creates the installation's virtual
  environment from `deploy/sherpa/requirements.txt`, writes the unit with that
  root substituted, reloads the manager, and enables and starts the service.
- **DEPLOY-18** The README says how to install the speech service and its models,
  and how to read its log.

## Implementation

- `deploy/stem.service` — the unit (DEPLOY-1 to DEPLOY-5)
- `deploy/install-service` — the installer (DEPLOY-6)
- `README.md` — installing it, and reading its log (DEPLOY-7)
- `deploy/piper.service` — the speech service's unit (DEPLOY-8 to DEPLOY-12)
- `deploy/sherpa.service` — the local speech service's unit (DEPLOY-14 to
  DEPLOY-16)
- `deploy/install-sherpa`, `deploy/sherpa/requirements.txt` — installing it
  (DEPLOY-17)

## Tests

- `test/voice_assistant/deploy_test.exs` (DEPLOY-1, DEPLOY-2, DEPLOY-3, DEPLOY-4, DEPLOY-5) — reads the shipped unit and asserts the shape the requirements name.
- `test/voice_assistant/deploy_test.exs` (DEPLOY-8 to DEPLOY-12) — reads the
- `test/voice_assistant/deploy_test.exs` (DEPLOY-14 to DEPLOY-16) — reads the
  shipped speech service's unit and asserts the shape the requirements name.
- No test: DEPLOY-17 — running the installer needs the machine's python and the
  models it downloads, so it is a review rule; the test above covers the files it
  installs.
  shipped Piper unit and asserts the shape the requirements name.
- No test: DEPLOY-6 — running the installer goes through the live user manager, so it is a review rule; the test above covers the file it installs.
- No test: DEPLOY-7, DEPLOY-13 — whether a README says a thing well is a
  review rule.
