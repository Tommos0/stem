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
- **LAB-4** Only a page that runs synthesis writes audio to the socket; the
  other pages' calls send control events alone.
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

## Configuration

- `:lab` — the vendors each stage's picker offers and the models to choose from,
  as `vendors: %{stt: [...], llm: [...], tts: [...]}`: an entry is a name, the
  provider module, and its models (and, for synthesis, its voices). A stage with
  no entry offers no choice and uses its configured provider (PROV-6).

## Terms

- **Lab page** — a page that runs a subset of the pipeline's stages, in the
  pipeline's own order.

## Out of scope

- Measuring latency: a lab page shows what happened, and the numbers are the
  harness's (`specs/latency.md`, LAT-6).
- A page per vendor, or two vendors compared on one page.
- Saving a lab run, or replaying one.

## Implementation

- `lib/voice_assistant/lab.ex` — the pages, the stages each runs, and the
  vendors and models configuration offers (LAB-1, LAB-2, LAB-7, LAB-8)
- `lib/voice_assistant_web/controllers/lab_controller.ex` — the pages and their
  pickers (LAB-2, LAB-7, LAB-10)
- `lib/voice_assistant_web/lab_socket.ex` — the socket that fixes the stages a
  call runs (LAB-1, LAB-3, LAB-4)
- `assets/js/lab.js` — the page's client: the text box as input, the pickers,
  and the panes (LAB-3, LAB-4, LAB-5)

## Tests

- `test/voice_assistant/lab_test.exs` (LAB-1, LAB-2, LAB-7, LAB-8) — a page's stages are the ones its socket names and no other stage is opened; the pickers are the vendors and models configuration offers for each stage; and a vendor or model it does not offer is refused with no call started.
- `test/voice_assistant_web/controllers/lab_controller_test.exs` (LAB-2, LAB-3, LAB-4, LAB-6, LAB-10) — every page has its own route and the home page lists them; a page whose first stage is detection carries the microphone control and a page whose first stage is the model or synthesis carries a text box; a page that runs synthesis carries the audio player and the others do not; and a page carries the log pane.
- `test/voice_assistant_web/lab_socket_test.exs` (LAB-1, LAB-4, LAB-5, LAB-9) — a call on a lab socket runs its stages and no others, audio arrives only when synthesis is one of them, a choice made on the page reaches the call, and the configuration is the same afterwards.
- No test: LAB-11 — that the lab drives the same call process, detector and
  stage handles as the full page is the shape of the code rather than a
  behaviour a test can see: the lab's own tests run those same modules.
