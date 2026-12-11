# Sessions

Status: Draft

A session is one conversation that outlives the connection it was held over: an
id, a transcript and the calls made in it, kept on disk, so that coming back to
the assistant tomorrow continues what you were saying today rather than starting
from nothing. The main page is where that happens — the session last used is the
one it shows, the ones before it are listed beside it to be continued, and a new
one is a button away.

A call is one WebSocket connection running part of a session — one browser tab,
one microphone, one stretch of speech — and it is a process, which is the whole
reason this is written in Elixir: one per call, registered by id, holding the
socket, the conversation and the utterance trees it starts, so a call's audio
never queues behind another call's compile, and what belongs to one conversation
is in one place to be shut down. The supervision choice is the interesting one:
a call's child spec is temporary. Restarting a call into a conversation whose
client has gone produces a process talking to nobody, spending the user's money,
and a "restart intensity" that means the next real call is refused. A call that
crashes is dead, and says so in its transcript.

## Requirements

- **SESS-1** A call is a process under a `DynamicSupervisor`, registered by call
  id.
- **SESS-2** A call's child spec is temporary: a call that crashes is not
  restarted.
- **SESS-3** A call that ends, whether it finished or crashed, writes its final
  state to its transcript with the reason.
- **SESS-4** Concurrent calls are capped per user, and a call over the cap is
  refused with a reason the client is told.
- **SESS-5** A call owns the utterance trees it starts and shuts them down when
  it ends.
- **SESS-6** An utterance still running when its call ends is terminated, and
  the usage it had already incurred is recorded.
- **SESS-7** A session has an id, the time it was created and the time it was
  last used, and it outlives the server process and the browser tab it was
  started from.
- **SESS-8** A call belongs to at most one session, and a session's calls are
  kept in the order they happened.
- **SESS-9** A session's transcript and the records of its calls are kept in a
  directory of the session's own under the data directory
  (`specs/conversation.md`, CONV-1; `specs/recording.md`, REC-2).
- **SESS-10** A call started for a session continues it: the model's context is
  built from that session's transcript (`specs/conversation.md`, CONV-4,
  CONV-7).
- **SESS-11** A call started for no session begins one, and the session it began
  is the one the call answers with.
- **SESS-12** The main page shows the session last used, with the call page's
  conversation and microphone, and a call started there continues that session.
- **SESS-13** The main page lists the sessions, newest first by last use, and a
  session is continued from the list.
- **SESS-14** A session is named by the first transcript in it that the user
  said — spoken or typed — cut to one line, and the list says when each session
  was last used.
- **SESS-15** The main page starts a new session, and a call started after that
  is the new session's first.
- **SESS-16** A session's page is a route of its own, named by the session's id,
  and is the call page for that session (SESS-12).

- **SESS-17** The call page carries a text box beside the microphone: a message
  sent from it starts a call when none is running and is otherwise a turn of
  the call already running (`specs/transport.md`, XPORT-16, XPORT-17).

- **SESS-18** The main page shows the call panel above the list of sessions: the
  microphone, the text box and the transcript first, the sessions to continue
  below them.

- **SESS-19** The main page opens with the button that begins a new session and
  the call panel, with no heading and no introductory paragraph above it.

- **SESS-20** The call panel puts the microphone control first and the text box
  directly under it, above the conversation, which holds what the session has
  already said (`specs/conversation-view.md`, VIEW-9).

## Terms

- **Session** — one conversation kept between connections: an id, a transcript
  and the calls made in it. It is not the browser's session
  (`specs/auth.md`, AUTH-2), which is a cookie, and not the call process below.
- **Call** — one conversation over one WebSocket, from the socket opening to it
  closing or going idle.

## Stored data

A session is a directory under the data directory, named by its id, holding its
transcript (`specs/conversation.md`, CONV-1) and one directory per call
(`specs/recording.md`, REC-2). Nothing wrote this shape before, so there is
nothing older to read and nothing to migrate.

## Out of scope

- Moving a call to another node, or surviving a server restart with the call
  still live: a restart ends the call, and the transcript says so.
- Reattaching a browser tab to a call that is already running: a session is
  continued by a new call, not by a second socket joining the one in flight.
- Deleting or renaming a session, or editing its transcript.
- A session shared between users, or reached from another machine: there is one
  user on one server (AUTH is phase 7).

## Implementation

- `lib/voice_assistant/session.ex` — the sessions on disk: beginning one,
  listing them, and the calls a session holds (SESS-7 to SESS-11, SESS-13,
  SESS-14)
- `lib/voice_assistant_web/controllers/page_controller.ex` — the main page and a
  session's page (SESS-12, SESS-15, SESS-16)
- `lib/voice_assistant_web/components/call_components.ex` — the call panel and
  the text box directly under its microphone (SESS-17, SESS-20)
- `lib/voice_assistant_web/controllers/page_html/home.html.heex` — the main
  page's order: the new-session button, the call panel, the sessions below it
  (SESS-18, SESS-19)

## Tests

- `test/voice_assistant/session_test.exs` (SESS-7, SESS-9, SESS-13, SESS-14, SESS-16) — a session is a directory under the data directory with a transcript; it is named by the first thing said in it; the sessions are listed newest use first; and an id that is not one is not a session.
- `test/voice_assistant/call_test.exs` (SESS-1, SESS-2, SESS-3, SESS-5, SESS-6, SESS-8, SESS-9, SESS-10, SESS-11) — a call is started under the call supervisor and registered by its id; its child spec is temporary; it writes its events to its session's transcript and its end with the reason; it takes the utterance trees it started down with it; it begins a session when it is started for none; and a call for a session is asked with what that session said before it.
- `test/voice_assistant_web/call_socket_test.exs` (SESS-8, SESS-10, SESS-11) — a `start` continues the session it names, begins one when it names none, and is refused when the session it names is not there.
- `test/voice_assistant_web/controllers/page_controller_test.exs` (SESS-12, SESS-13, SESS-15, SESS-16, SESS-17, SESS-18, SESS-19, SESS-20) — the main page shows the session last used and lists the sessions, starts a new one, and a session's page is that session's with what it said; both pages carry the text box a message is typed in, directly under the microphone; and the main page opens with the new-session button above the call panel, the sessions below it, and no heading or introduction above either.
- No test: SESS-4 — a concurrent-call cap is per user, and there is one user on one server until keys and users arrive (phase 7, `specs/auth.md`).
