# Stage lab

Status: Draft

The pipeline is one chain, and from the top every way it can fail looks the
same: nothing comes out. A page that runs the whole chain cannot say whether
the detector heard the speech, whether the vendor transcribed it, whether the
model answered or whether synthesis failed, and the failures worth chasing are
exactly the silent ones. So each stage and each adjacent pair gets a page of its
own. What makes it worth having is that a lab page is not a second pipeline: it
dials the same socket, runs the same call process, the same voice-activity
detection and the same stage handles as the full page, and differs only in which
stages it opens. A lab built the other way — its own smaller pipeline — would
answer a question about itself and not about the thing that is broken.

A lab page is also how the input a stage was given is looked at, which is the
other half of a strange result: speech to text that answers oddly has three
suspects — the microphone, the browser's capture and the recogniser — and only
the audio the stage was actually fed tells them apart. A second recording of
the room would not: it is the stage's own input that has to be heard again, and
the recording page (LAB-12) offers exactly that, an utterance at a time, beside
the transcript it produced.

A trace is the other reading of the same events. The log pane is one line per
event in the order they happened, which is what a strange call is read from;
but “exactly what happened when” needs the time each thing happened at, the
stage it came from, the figures its line is about, and the raw input the
detector was fed — a meter over the call rather than a paragraph per line. So a
lab page shows its call's events as a trace too: one lane per source on a single
timeline with the call's states behind them, the same entries as rows with their
figures, and, beside them, the frames the detector heard. It is the same call,
the same stages and the same log lines (LOG-8, LOG-9); only the reading is
richer. What the page looks like: [`docs/lab-trace.svg`](../docs/lab-trace.svg).

A trace is also where a wrong transcript is checked against the sound that
produced it. A request's audio is a prefix of its utterance's: the stage's
buffer only ever grows (PROV-2), and the call's capture of that utterance's
audio starts where the stage's buffer starts — at the pre-roll the utterance
began with (TURN-10). So a page needs no second copy of the audio to play a
request back: the capture it is sent already holds it, as far as the length its
own line gives (LAB-13, LAB-30).

## Requirements

- **LAB-1** A lab page's stages are fixed by the socket the page dials and not
  by anything the client sends: a call started there opens exactly those stages,
  and a stage the page does not run is never opened and never asked anything.
- **LAB-2** There is a page for detection alone, for detection with speech to
  text, for detection with speech to text and the model, for the model alone,
  for synthesis alone, and for the model with synthesis.
- **LAB-3** A page whose first stage is detection takes its input from the
  microphone; a page whose first stage is the model or synthesis takes its input
  from a text box on the page, and the text is what that stage is given.
- **LAB-4** Only a page that runs synthesis is written the pipeline's reply as
  audio frames; the other pages' calls send control events alone.
- **LAB-5** A page shows what its last stage produced, and nothing a stage it
  does not run produced.
- **LAB-6** A page shows its call's log (LOG-5).
- **LAB-7** For each stage it runs, a page offers the vendors and models
  configuration makes available for that stage, and the call it starts uses what
  was chosen.
- **LAB-8** A vendor or model configuration does not offer for that stage is
  refused, and the call is not started.
- **LAB-9** A choice applies to the call it started and changes no
  configuration.
- **LAB-10** Each page has a route of its own, and the home page lists them.
- **LAB-11** A lab page drives the same call process, the same voice-activity
  detection and the same stage handles as the full page (PIPE-1, TURN-3,
  PROV-2).
- **LAB-12** One of the lab's pages is the recording page: its input is the
  microphone, and it runs detection and speech to text.
- **LAB-13** For each utterance a recording page's call sends to speech to
  text, the page is given that stage's own input — the frames it was fed, in
  the order it was fed them — with the audio's length and the loudest sample in
  it.
- **LAB-14** A call captures its speech to text input when the page it was
  started for asks for it, and no capture is sent for a page that does not:
  there being one is the page's own fact and not a client's message (LAB-1,
  LAB-9).
- **LAB-15** A capture travels on the control channel as a JSON message
  (XPORT-4) and never as an audio frame (LAB-4).
- **LAB-16** A page plays a capture when the user asks it to and never as it
  arrives, and it offers the section to save as a file of its own.
- **LAB-17** A capture carries at most `:capture_max_ms` of an utterance's
  audio, and a section whose audio was cut says so.

- **LAB-18** One of the lab's pages runs every stage — detection, speech to
  text, the model and the voice — takes the microphone as its input, and asks
  for the audio speech to text was given (LAB-12).
- **LAB-19** A lab page shows the trace of its own call: an entry for each event
  its call and the stages it runs emit, and no entry from a stage the page does
  not run (LAB-1, LAB-5).
- **LAB-20** A trace entry is one of its call's log lines, with the time, the
  source, the kind and the figures that line carries (LOG-2, LOG-8, LOG-9).
- **LAB-21** A page draws its trace as a timeline: one lane per source, one for
  the raw input (LAB-23), each entry at the time it happened, and the call's
  states as bands behind the lanes.
- **LAB-22** A page lists its trace as one row per entry, newest last, showing
  the entry's time, source, kind and figures, and selecting a row shows every
  figure of that entry.
- **LAB-23** A page whose input is the microphone draws the raw input: the
  level of each `:trace_sample_ms` of the frames its call received, against the
  detector's two thresholds (TURN-3).
- **LAB-24** A call sends the levels of its inbound frames when the page it was
  started for asks for it — one sample per `:trace_sample_ms` of audio, carrying
  the loudest level of the frames it covers and how many frames that is — and
  sends none for a page that does not ask (LAB-9, LAB-14).
- **LAB-25** A level sample reaches the page as a JSON control message (XPORT-4)
  and never as an audio frame (LAB-4).
- **LAB-26** A page keeps at most `:trace_samples` level samples and drops the
  oldest (LOG-6).
- **LAB-27** A page holds its trace still when asked to, goes on following it
  when asked again, and clearing it starts an empty one.
- **LAB-28** A page offers its trace as a file to save (LAB-16).
- **LAB-29** Nothing on the audio path waits on a level sample (LAT-1, LAT-2).
- **LAB-30** A capture says which utterance it is, and a speech-to-text
  request's entry says which utterance's audio it was given, so a page can put
  a request together with the audio of it (LAB-13).
- **LAB-31** A page plays the audio a speech-to-text request was given — the
  first `audio_ms` of that utterance's capture — when the user asks it to and
  never as it arrives (LAB-16), and a request whose audio the capture does not
  hold in full (LAB-17) plays what it holds.
- **LAB-32** A picker carries, for each vendor it offers, that vendor's models
  and — for synthesis — its voices, so the page can offer the choices the
  vendor it is set to really has without asking the server (LAB-7).
- **LAB-33** Changing a picker's vendor offers that vendor's models, and its
  voices for synthesis, keeping the model on show when the new vendor has it
  too; a model the chosen vendor does not offer is not one the page leaves on
  show, so the choice a call is started with names a vendor and a model that
  vendor offers (LAB-7, LAB-8).
- **LAB-34** The call a page starts runs the machine's `:voice` settings as any
  call does — the clause lengths, the detector's window and the stage budgets
  each provider declares for itself (LAT-9) among them — so a page measures the
  path a call runs; what the page asks for itself, its stages, its capture and
  its level samples, is added to them and takes nothing of the machine's away.

## Configuration

- `:lab` — the vendors each stage's picker offers and the models to choose from,
  as `vendors: %{stt: [...], llm: [...], tts: [...]}`: an entry is a name, the
  provider module, and its models (and, for synthesis, its voices). A stage with
  no entry offers no choice and uses its configured provider (PROV-6).
- `:capture_max_ms` (`:voice`) — how much of an utterance's audio a capture may
  carry; the audio past it is left out and the section says so (LAB-17).
- `:trace_sample_ms` (`:voice`) — how much of a call's inbound audio one level
  sample covers (LAB-24).
- `:trace_samples` (`:voice`) — how many level samples a page keeps (LAB-26).

## Terms

- **Lab page** — a page that runs a subset of the pipeline's stages, in the
  pipeline's own order.
- **Level sample** — the loudest level of the frames one `:trace_sample_ms` of a
  call's inbound audio covers, with how many frames that is (LAB-24).

## Out of scope

- Measuring latency: a lab page shows what happened, and the numbers are the
  harness's (`specs/latency.md`, LAT-6).
- A page per vendor, or two vendors compared on one page.
- Saving a lab run, or replaying one: a lab page's call belongs to no session
  and leaves no record (`specs/recording.md`, REC-1).
- Measuring latency from the trace: where an event happened is the trace's
  business, and the numbers are the harness's (`specs/latency.md`, LAT-6).
- Comparing two calls' traces, or a trace that outlives the page: a page's trace
  is its own call's, in the page's memory, and a call that has ended has none.

## Implementation

- `lib/voice_assistant/lab.ex` — the pages, the stages each runs, and the
  vendors and models configuration offers (LAB-1, LAB-2, LAB-7, LAB-8)
- `lib/voice_assistant/call.ex` — the level samples a call sends the page that
  asked for them (LAB-24)
- `lib/voice_assistant_web/socket_events.ex` — a level sample as the message the
  page is sent (LAB-25)
- `lib/voice_assistant_web/controllers/lab_controller.ex` — the pages and their
  pickers (LAB-2, LAB-7, LAB-10, LAB-32)
- `assets/js/lab.js` — the trace: the lanes, the rows, the raw input, holding
  it still and saving it (LAB-21, LAB-22, LAB-23, LAB-27, LAB-28)
- `lib/voice_assistant_web/lab_socket.ex` — the socket that fixes the stages a
  call runs (LAB-1, LAB-3, LAB-4)
- `assets/js/lab.js` — the page's client: the text box as input, the pickers,
  the panes and the sections (LAB-3, LAB-4, LAB-5, LAB-16, LAB-33)
- `lib/voice_assistant/call.ex` — the audio a call keeps for the page that asked
  for it, and the level it reached (LAB-13, LAB-14, LAB-17)

## Tests

- `test/voice_assistant/lab_test.exs` (LAB-1, LAB-2, LAB-7, LAB-8, LAB-13, LAB-14, LAB-17) — a page's stages are the ones its socket names and no other stage is opened; the pickers are the vendors and models configuration offers for each stage; a vendor or model it does not offer is refused with no call started; the recording page's call is given the audio speech to text was fed, frame for frame, with its length and its loudest sample; a capture is cut at `:capture_max_ms` and says so; and a page that asks for no capture is sent none.
- `test/voice_assistant_web/controllers/lab_controller_test.exs` (LAB-2, LAB-3, LAB-4, LAB-6, LAB-10, LAB-12) — every page has its own route and the home page lists them; a page whose first stage is detection carries the microphone control and a page whose first stage is the model or synthesis carries a text box; a page that runs synthesis carries the audio player and the others do not; a page carries the log pane; and the recording page carries the pane its sections are shown in, which no other page does.
- `test/voice_assistant_web/lab_socket_test.exs` (LAB-1, LAB-4, LAB-5, LAB-9, LAB-15) — a call on a lab socket runs its stages and no others, audio arrives only when synthesis is one of them, a choice made on the page reaches the call, the configuration is the same afterwards, and a capture reaches the page as a JSON control message carrying the frames the stage was fed and never as a binary frame.
- `test/voice_assistant/lab_test.exs` (LAB-18, LAB-24) — the trace page runs
  every stage and asks for the audio speech to text was given; and a call sends
  one level sample per `:trace_sample_ms` of the frames it received, carrying
  the loudest level and the number of frames it covers, and sends none for a
  page that did not ask.
- `test/voice_assistant/lab_test.exs` (LAB-34) — a call started from a page's
  settings runs the machine's `:voice` settings, the detector's window and the
  stage budgets among them, and a setting the call names for itself goes over
  them.
- `test/voice_assistant_web/lab_socket_test.exs` (LAB-19, LAB-20, LAB-25,
  LAB-30) — a page is sent the entries of the stages it runs and the call's own
  and no entry of a stage it does not run; an entry carries its time, its
  source, its kind and its figures; the capture of an utterance says which
  utterance it is; and a level sample reaches the page as a JSON control message
  and never as a binary frame.
- `test/voice_assistant_web/controllers/lab_controller_test.exs` (LAB-21,
  LAB-22, LAB-23) — a page carries the trace's timeline with a lane per source
  and its rows, and the raw input's pane on a page whose input is the microphone
  and not on one whose input is text.
- `test/voice_assistant_web/controllers/lab_controller_test.exs` (LAB-32) — a
  picker carries each vendor it offers, with that vendor's models and, for
  synthesis, its voices.
- `test/voice_assistant/call_test.exs` (LAB-29, LAB-30) — the level samples
  reach the socket while the outbound audio keeps flowing (LOG-4); and a
  request's line and the capture of its utterance name the same utterance.
- No test: LAB-26 — keeping the last `:trace_samples` samples and dropping the
  oldest is the browser's, and nothing here runs a browser (LOG-6).
- No test: LAB-27 — holding the trace still, following it again and clearing it
  are the browser's (XPORT-7).
- No test: LAB-28 — saving the trace as a file is the browser's, as a capture's
  is (LAB-16).
- No test: LAB-31 — playing a request's audio is the browser's, as playing a
  capture is (LAB-16).
- No test: LAB-33 — offering a vendor's models and voices when the picker's
  vendor changes is the browser's, and nothing here runs a browser (XPORT-7).
- No test: LAB-11 — that the lab drives the same call process, detector and
  stage handles as the full page is the shape of the code rather than a
  behaviour a test can see: the lab's own tests run those same modules.
- No test: LAB-16 — playing a section and saving it are the browser's, and
  testing them needs a browser (XPORT-7).
