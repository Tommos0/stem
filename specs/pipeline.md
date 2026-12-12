# Pipeline

Status: Draft

A call's audio path is a pipeline that runs while you are still speaking, not a
round trip over a finished clip. The legacy app this replaced POSTed a recording
and waited for a whole reply — simple, and nowhere near fast enough: the user
hears the microphone close, then several seconds of nothing. So the shapes here
are all chosen for one thing, that a stage can start before its input is
finished: partial hypotheses, token deltas, clause-by-clause synthesis, and a
cancellation that reaches every stage at once because each utterance is its own
supervised process tree. What the stages must achieve is `specs/latency.md`
(LAT); how the user drives them is `specs/turn-taking.md` (TURN). The whole chain in one picture, with the requirement IDs on it: [`docs/pipeline.png`](../docs/pipeline.png).

## Requirements

- **PIPE-1** One process owns a call: its socket, its conversation and the
  utterance trees it starts.
- **PIPE-2** Each utterance runs in a supervised child of the call, so
  cancelling that utterance is a shutdown of its subtree and not a flag a stage
  has to poll.
- **PIPE-3** Each stage streams: speech to text yields partial and final
  hypotheses, the model yields text deltas and tool calls, and synthesis yields
  audio chunks as they are produced.
- **PIPE-4** A reply is cut at clause boundaries and each clause is synthesized
  as soon as it is complete, so the first clause is being spoken while later
  ones are still being written.
- **PIPE-5** A generation started from a partial hypothesis is abandoned when
  the final transcript differs from the partial it started on, and no audio from
  the abandoned generation is played.
- **PIPE-6** Every stage call is cancellable, and a cancelled call closes its
  provider's stream rather than leaving it open to be read later.
- **PIPE-7** A stage failure ends the utterance and not the call: the assistant
  says the stage failed, and the call returns to listening.
- **PIPE-8** Each stage stamps a start and an end for every utterance, and the
  call writes those stamps to its transcript.
- **PIPE-9** A turn's model request carries the utterance's final transcript
  and, as the turn goes on, the results of the tools the model asked for; it
  carries no partial hypothesis.
- **PIPE-10** The first sentence end within `:clause_max_chars` ends a clause;
  text that has run past that length without one is cut at its last comma
  inside the length, or failing that at its last word boundary, so a sentence
  end is preferred to a comma and a comma to a space, and a word with no
  boundary inside the length is held back whole rather than split. A comma that
  would leave a clause shorter than `:clause_min_chars` is not a boundary: the
  cut falls at the last word boundary inside the length instead, so a reply that
  opens with "Ja," or "Nou, " is not spoken as two pieces with a sentence end
  between them.

- **PIPE-11** The model's reasoning is not the reply: what the model reasons is
  emitted as an event of its own and never reaches the clause cutting, the
  synthesis or the reply's lines in the transcript, so nothing it thinks is
  spoken.

- **PIPE-12** The default system prompt says the reply is spoken aloud, and
  keeps the reply to what speech can carry: one or two short sentences of plain
  spoken language, and none of what can only be read — file paths, code,
  commands, URLs, hashes and other long identifiers — with a thing named in
  words where its written form would have been read out. It is the call's
  `:system_prompt` setting, so a call that carries a prompt of its own is asked
  with that one instead.

## Terms

- **Utterance** — one spoken turn by the user and everything the assistant does
  in response, from the end of their speech to the end of its audio.
- **Clause** — a length of reply text that can be spoken on its own: a sentence,
  or a fragment split at a comma when the sentence is long.
- **Partial** — a hypothesis from speech to text that a later one may replace.
- **Final** — the hypothesis for an utterance that the pipeline commits to.

## Implementation

- `lib/voice_assistant/call.ex` — the call process (PIPE-1)
- `lib/voice_assistant/utterance.ex` — the utterance subtree (PIPE-2, PIPE-6)
- `lib/voice_assistant/pipeline.ex` — the stages, clause cutting and the stamps
  (PIPE-3, PIPE-4, PIPE-5, PIPE-8, PIPE-10, PIPE-12), and the default prompt a
  call with none of its own is asked with (PIPE-12)
- `config/config.exs` — the `:system_prompt` a call is asked with (PIPE-12)
- `lib/voice_assistant/speech/stt.ex`, `speech/tts.ex`,
  `chat/llm.ex` — the streaming behaviours (PIPE-3, PIPE-6)

## Tests

- `test/voice_assistant/call_test.exs` (PIPE-1, PIPE-3, PIPE-6, PIPE-7, PIPE-8) — the call process owns the call and the events it sends, the utterance streams its audio back as it produces it, a hypothesis reaches the socket while the user is still speaking, the utterance's time to first audio is stamped from the end of speech, a barge-in closes the speech-to-text stage so that the interrupted utterance emits no final, and a stage that failed is stopped rather than left asking its vendor for the rest of the call, the assistant says the stage failed, and the call returns to listening.
- `test/voice_assistant/call_test.exs` (PIPE-2) — a barge-in during a reply is a shutdown of the utterance's subtree and not a flag a stage has to notice: the utterance process the call started, the model's and synthesis's streams under it and the vendor request the model's stream had in flight all end with it, and no stream writes another frame.
- `test/voice_assistant/pipeline_test.exs` (PIPE-3, PIPE-4, PIPE-9, PIPE-10) — a reply is cut into clauses at a sentence end while the text is inside the clause length and at a comma once it is past it, a cut past the length falls at the last space when there is no comma and at the space when the only comma inside the length would leave a clause shorter than `:clause_min_chars`, a word with no boundary inside the length is held back whole, a number is not split across two clauses, and the model's request carries the final transcript and the results of the tools the model asked for, and no partial; and `test/voice_assistant/call_test.exs` (PIPE-4) — a clause is synthesized as soon as it is complete, so the first clause's audio arrives while the rest of the reply is still being written.
- `test/voice_assistant/call_test.exs` (PIPE-11) — the model's reasoning reaches
  the page and the transcript as reasoning and is neither cut into a clause nor
  synthesized: no audio is produced for it, and the reply's clauses carry only
  what the model said.
- `test/voice_assistant/pipeline_test.exs` (PIPE-12) — the prompt a turn is
  asked with says the reply is spoken aloud and leaves out what can only be
  read, and a `:system_prompt` of the call's own is what a request carries in
  its place.
- No test: PIPE-5 — a generation is started on the final transcript, so nothing is started on a partial and abandoned when the final differs from it; starting one earlier is a latency decision of its own, and PROV-11 is what would make a partial safe to start on.
