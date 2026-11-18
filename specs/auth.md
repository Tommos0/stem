# Access, keys and spend

Status: Draft

Elia has no authentication, and says so: it is a coding agent on your own
machine, and binding a socket to the page that served it is the whole policy. A
microphone is not the same kind of surface. A voice call carries whatever is
said near it, it costs real money per minute, and it can run tools — so this
spec puts a user in front of a call, a key per stage that belongs to that user,
a cap on how many calls run at once, and a cap on what a day may cost. The spend
cap is the one that matters most: every stage is billed by the second or the
token, and an assistant that answers a conversation the user walked away from is
a bill with no ceiling unless something enforces one.

## Requirements

- **AUTH-1** A user authenticates before a call exists, and no call exists
  without a user.
- **AUTH-2** The socket handshake requires the session of the user the call
  belongs to, and is bound to the page this server served.
- **AUTH-3** No anonymous request reaches the audio path or a provider key.
- **AUTH-4** Provider keys belong to a user, are stored outside the repository,
  and are readable only by the account the server runs as.
- **AUTH-5** Spend is metered per call and per user per day, and a user may set
  the daily cap.
- **AUTH-6** Reaching the cap ends the running call with a spoken and written
  reason, and refuses a new one until the next day or a raised cap.
- **AUTH-7** A capability grant belongs to a user, is edited in the UI, and is
  read when a call starts (`specs/tools.md`, TOOL-2).
- **AUTH-8** A key that a provider rejects ends the call with a message that says
  which stage's key failed.

## Configuration

- `:max_concurrent_calls` — default 1, per user (SESS-4)
- `:daily_spend_cap_cents` — default set by the user, enforced by AUTH-5
- `:per_call_spend_cap_cents` — the ceiling for one runaway call

## Out of scope

- More than one user sharing a server, with roles or an admin.
- OAuth, SSO, or any identity provider: a local account and a password.
- Billing someone else: the meter exists to stop a bill, not to produce one.
- Encryption of keys beyond the file permissions of AUTH-4.

## Tests

- No test: AUTH-1 to AUTH-8 — no code yet; this is phase 7
  (`specs/plans/build-order.md`).
