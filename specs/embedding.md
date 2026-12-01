# Being framed by Elia

Status: Implemented

Stem's pages are shown inside Elia's: a call panel sits in a frame on Elia's
page, so a conversation can be read and continued where the work is being
described rather than in a second tab. Phoenix' default policy refuses that —
its `content-security-policy` names `frame-ancestors 'self'` and no one else —
so the framing is a decision this app has to make about itself, and this spec
says which origins it lets in and where that list comes from.

## Requirements

- **EMBED-1** Every page the browser pipeline serves carries a
  `content-security-policy` whose `frame-ancestors` names `'self'` and each
  origin in `:frame_ancestors`.
- **EMBED-2** `:frame_ancestors` is configuration read from `FRAME_ANCESTORS`,
  a comma-separated list of origins, and it names `https://elia.wolk.run` when
  the environment names none and no origin when the environment names an empty
  list.
- **EMBED-3** The policy is Phoenix' default with only `frame-ancestors`
  widened: `base-uri 'self'` stays as it is, and the other headers
  `:put_secure_browser_headers` sets — `referrer-policy`,
  `x-content-type-options`, `x-permitted-cross-domain-policies` — are still
  sent.

## Configuration

- `FRAME_ANCESTORS` — the origins allowed to frame a page, comma-separated
  (`https://elia.wolk.run,https://other.example`), read at boot in
  `config/runtime.exs`.

## Out of scope

- The embedding page's own side: the `iframe` element's `allow` attribute,
  without which a microphone cannot be opened inside the frame, and whether the
  browser sends Stem's cookie into a frame at all.
- Which origins Elia itself may embed, and Elia's own headers.

## Implementation

- `lib/voice_assistant_web/secure_headers.ex` — the plug that writes the policy
  from `:frame_ancestors`.
- `lib/voice_assistant_web/router.ex` — the browser pipeline calls it before
  `:put_secure_browser_headers`, which leaves a policy already set alone.
- `config/runtime.exs` — reads `FRAME_ANCESTORS`.

## Tests

- `test/voice_assistant_web/embedding_test.exs` (EMBED-1 to EMBED-3) — a page
  the browser pipeline serves carries a policy naming `'self'` and the
  configured origins, another origin does not appear, the environment's list is
  what the policy names, and the rest of Phoenix' secure headers are still
  there.
