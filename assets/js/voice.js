// The call page's client (XPORT-1 to XPORT-8, TURN-2).
//
// No LiveView: binary audio and JSON control go over one WebSocket, and this
// file owns the page's state display. Capture runs in an AudioWorklet
// (/js/pcm-worklet.js); playback builds an AudioBuffer per frame and lets the
// AudioContext resample it back up.
//
// The context is asked for the transport's own rate, so the browser's resampler
// converts the microphone to 16 kHz (and the playback buffers need no
// conversion at all) instead of our decimating 48 kHz down by hand.

const SAMPLE_RATE = 16000
const FRAME_SAMPLES = 320 // 20 ms: the VAD's frame and LAT-2's detection grain
const WORKLET_URL = "/js/pcm-worklet.js?v=2" // bump when the worklet's DSP changes

export function mountCall() {
  const root = document.getElementById("call")
  if (!root) return

  const button = document.getElementById("call-mic")
  const stateEl = document.getElementById("call-state")
  const levelEl = document.getElementById("call-level")
  const timingEl = document.getElementById("call-timing")
  const transcriptEl = document.getElementById("call-transcript")
  const liveEl = document.getElementById("call-live")
  const foldAllEl = document.getElementById("call-fold-all")
  const textForm = document.getElementById("call-form")
  const textInput = document.getElementById("call-text")

  let ws = null
  let pending = [] // frames to send as soon as the socket is open
  let ctx = null
  let stream = null
  let worklet = null
  let mute = null
  let sources = []
  let nextPlayTime = 0
  let running = false
  // XPORT-13, XPORT-14: the frames are the capture's only sign of life, so the
  // page keeps their count, when the last one came, and whether the run of
  // silence it is in has been said.
  let frames = 0
  let lastFrameAt = 0
  let quietSaid = false
  let frameWatch = null

  const setState = (state) => {
    stateEl.textContent = state
    stateEl.className =
      "badge " +
      ({idle: "badge-ghost", listening: "badge-success", thinking: "badge-warning", speaking: "badge-info"}[state] ||
        "badge-ghost")
  }

  // The conversation as the page shows it (specs/conversation-view.md): a block
  // per turn, in the order the turns happened (VIEW-1), with the model's
  // reasoning folded under the reply it belongs to (VIEW-2) and the call's own
  // lines folded under the turn they happened in (VIEW-3). What a call did
  // before its first turn and after its last is the call's own block above and
  // below them (VIEW-4), and the page keeps at most LOG_LINES lines of it
  // (VIEW-11).
  const LOG_LINES = Number(transcriptEl?.dataset.lines) || 500

  const node = (tag, className, text) => {
    const el = document.createElement(tag)
    if (className) el.className = className
    if (text != null) el.textContent = text
    return el
  }

  // A block of the call's own lines: what it is, how many it holds, and the
  // lines themselves, newest last, opened on the newest (VIEW-5, VIEW-7).
  const eventBlock = (label) => {
    const section = node("section", "rounded-box bg-base-300 px-3 py-2")
    const details = node("details", "rounded-box bg-base-200 px-2 py-1")
    details.dataset.block = "events"
    details.open = foldAll
    const summary = node("summary", "cursor-pointer text-xs font-semibold tracking-tight text-base-content/50")
    const list = node("ol", "mt-2 space-y-1")
    details.append(summary, list)
    section.append(details)
    details.addEventListener("toggle", () => {
      if (!details.open) return
      const newest = list.lastElementChild
      if (newest && newest.scrollIntoView) newest.scrollIntoView({block: "nearest"})
    })
    const requests = requestFold("mt-1 rounded-box bg-base-200 px-2 py-1", (count) => `${label} · ${count} requests`)
    section.append(details, requests.details)
    const block = {section, details, summary, list, requests, title: label}
    labelEvents(block)
    return block
  }

  const labelEvents = (block) => {
    block.summary.textContent = `${block.title} · ${block.list.children.length}`
  }

  // The requests a block was asked with, folded away beside its lines (VIEW-15):
  // hidden until the block has one, and labelled with how many it holds by then.
  const requestFold = (className, header) => {
    const details = node("details", className)
    details.dataset.block = "requests"
    details.open = foldAll
    details.hidden = true
    const summary = node("summary", "cursor-pointer text-xs font-semibold tracking-tight text-base-content/50")
    const list = node("div", "mt-2 space-y-2")
    details.append(summary, list)
    const fold = {details, summary, list, header}
    fold.summary.textContent = header(0)
    return fold
  }

  const labelRequests = (fold) => {
    fold.summary.textContent = fold.header(fold.list.children.length)
  }

  // One line of the call (VIEW-3): when it happened, its source, its kind and
  // what it said, as the server sent it (LOG-2, LOG-8, LOG-9).
  const eventLine = (message) => {
    const line = node("li", "font-mono text-[11px] leading-5 text-base-content/60")
    line.append(
      node("span", "text-base-content/40", message.at == null ? "" : `+${elapsed(message.at)} `),
      node("span", "badge badge-ghost badge-xs", message.source || ""),
      node("span", "text-base-content/50", message.kind || ""),
      document.createTextNode(` ${message.text || ""}`),
    )
    return line
  }

  const elapsed = (ms) => (ms < 1000 ? `${ms} ms` : `${(ms / 1000).toFixed(1)} s`)

  // The lines this call has shown, oldest first, so the page can drop the ones
  // over its limit rather than grow without bound (VIEW-11).
  let shown = []
  let before = null
  let ended = null

  const addEvent = (block, message) => {
    const line = eventLine(message)
    block.list.append(line)
    block.section.classList.remove("hidden")
    shown.push({block, line})
    while (shown.length > LOG_LINES) {
      const oldest = shown.shift()
      oldest.line.remove()
      labelEvents(oldest.block)
    }
    labelEvents(block)
  }

  // VIEW-4: the call's own lines, above its first turn and below its last.
  const callBlock = (label) => {
    const block = eventBlock(label)
    block.section.classList.add("hidden")
    return block
  }

  const beforeBlock = () => {
    if (!before) {
      before = callBlock("call start")
      if (liveEl) liveEl.prepend(before.section)
    }
    return before
  }

  // A notice of the page's own — the microphone it could not open, the socket
  // that closed — which is neither a turn's text (LOG-7) nor an event of the
  // call's: it is the page's, in a block of its own (VIEW-12).
  const notice = (text) => {
    if (!liveEl) return
    const block = callBlock("page")
    block.list.append(node("li", "font-mono text-[11px] leading-5 text-base-content/60", text))
    block.section.classList.remove("hidden")
    labelEvents(block)
    liveEl.append(block.section)
  }

  // One message of a request (VIEW-14): its role, what it carried — its content,
  // or the tool call it named or answered — and the id of the call it answers.
  const messageLine = (carried) => {
    const line = node("li", "rounded-box bg-base-200 px-2 py-1")
    line.dataset.message = carried.role || ""
    line.append(node("span", "badge badge-ghost badge-xs", carried.role || ""))

    if (carried.tool_call_id) {
      line.append(node("span", "ml-1 font-mono text-[11px] text-base-content/40", carried.tool_call_id))
    }

    if (typeof carried.content === "string" && carried.content !== "") {
      line.append(node("p", "mt-1 whitespace-pre-wrap break-words font-mono text-[11px] leading-5 text-base-content/70", carried.content))
    }

    for (const call of carried.tool_calls || []) {
      const name = call.function ? call.function.name : ""
      const args = call.function ? call.function.arguments : ""
      line.append(node("p", "mt-1 whitespace-pre-wrap break-words font-mono text-[11px] leading-5 text-base-content/70", `${name}(${args})`))
    }

    return line
  }

  // One request the model was asked with (VIEW-14): when it was made, the stage
  // that made it, what answered it — the provider, the model and the tools it
  // offered (REC-17) — and every message it carried, in the order it carried
  // them.
  const requestEntry = (message) => {
    const entry = node("section", "rounded-box bg-base-300 px-2 py-1")
    entry.dataset.request = "1"

    const head = node("p", "font-mono text-[11px] leading-5 text-base-content/50")
    head.append(
      node("span", "", message.at == null ? "" : `+${elapsed(message.at)} · `),
      node("span", "", `${message.source || ""} · ${message.text || ""}`),
    )

    const figures = message.figures || {}
    const answered = [figures.provider, figures.model].filter(Boolean).join(" · ")
    const tools = Array.isArray(figures.tools) ? figures.tools.length : 0
    const about = [answered, tools ? `${tools} tools` : null].filter(Boolean).join(" · ")
    if (about) head.append(node("span", "text-base-content/40", ` · ${about}`))

    entry.append(head)

    const list = node("ol", "mt-1 space-y-1")
    for (const carried of message.messages || []) list.append(messageLine(carried))
    entry.append(list)

    return entry
  }

  // The requests a block was asked with, oldest first, and the page keeps at
  // most its own number of them (VIEW-11, VIEW-16).
  let shownRequests = []

  const addRequest = (block, message) => {
    const fold = block.requests
    fold.details.hidden = false
    block.section.classList.remove("hidden")

    const entry = requestEntry(message)
    fold.list.append(entry)
    labelRequests(fold)

    shownRequests.push({fold, entry})
    while (shownRequests.length > LOG_LINES) {
      const oldest = shownRequests.shift()
      oldest.entry.remove()
      labelRequests(oldest.fold)
    }
  }

  // VIEW-13, VIEW-16, VIEW-17: a request goes under the turn it was made while,
  // and to the call's own block when no turn is being said.
  const appendRequest = (message) => {
    if (!liveEl) return
    addRequest(ended || (openTurn ? openTurn : beforeBlock()), message)
  }

  // A turn: what was said, the reply it was answered with, and the three folded
  // blocks under it — the model's reasoning (VIEW-2), the requests it was asked
  // with (VIEW-13) and the call's lines while this was the turn (VIEW-3).
  const turnBlock = () => {
    const section = node("section", "rounded-box bg-base-300 px-3 py-2")
    section.dataset.turn = "1"

    const said = node("p", "whitespace-pre-wrap")
    const text = node("span")
    said.append(node("span", "text-base-content/40", "you: "), text)

    const answer = node("p", "mt-1 whitespace-pre-wrap hidden")
    const reply = node("span")
    answer.append(node("span", "text-base-content/40", "assistant: "), reply)

    const reasoning = node("details", "mt-2 rounded-box bg-base-200 px-2 py-1 hidden")
    reasoning.dataset.block = "reasoning"
    reasoning.open = foldAll
    const reasoningSummary = node("summary", "cursor-pointer text-xs font-semibold tracking-tight text-base-content/50")
    const reasoningText = node("p", "mt-2 whitespace-pre-wrap text-xs leading-5 text-base-content/60")
    reasoning.append(reasoningSummary, reasoningText)

    const requests = requestFold("mt-2 rounded-box bg-base-200 px-2 py-1", (count) => `requests · ${count}`)
    const events = callBlock("events")
    section.append(said, answer, reasoning, requests.details, events.section)

    return {
      section,
      text,
      answer,
      reply,
      reasoning,
      reasoningSummary,
      reasoningText,
      requests,
      events,
    }
  }

  let turns = 0
  let openTurn = null

  const startTurn = () => {
    openTurn = turnBlock()
    if (liveEl) liveEl.append(openTurn.section)
    turns++
    return openTurn
  }

  // The turn a message belongs to: an utterance joins the turn being said, and
  // a new one begins once that turn has been answered.
  const saidTurn = () => {
    if (openTurn && openTurn.reply.textContent === "") return openTurn
    return startTurn()
  }

  const showTurn = (text) => {
    saidTurn().text.textContent = text
  }

  const growReply = (text) => {
    const turn = openTurn || startTurn()
    turn.answer.classList.remove("hidden")
    turn.reply.textContent += text
  }

  const growReasoning = (text) => {
    const turn = openTurn || startTurn()
    turn.reasoning.classList.remove("hidden")
    turn.reasoningText.textContent += text
    turn.reasoningSummary.textContent = `reasoning · ${turn.reasoningText.textContent.length} characters`
  }

  // LOG-5, VIEW-3: a line of the call goes under the turn it happened in, and
  // to the call's own block before its first turn and from its end (VIEW-4).
  const appendLog = (message) => {
    if (!liveEl) return
    if (!ended && message.kind === "call_end") {
      ended = callBlock("call end")
      liveEl.append(ended.section)
    }
    addEvent(ended || (openTurn ? openTurn.events : beforeBlock()), message)
  }

  const clearConversation = () => {
    turns = 0
    openTurn = null
    shown = []
    shownRequests = []
    before = null
    ended = null
    if (liveEl) liveEl.replaceChildren()
  }

  // VIEW-6: one switch opens every folded block at once, and closes them again.
  let foldAll = false

  const setFolds = (open) => {
    foldAll = open
    for (const details of transcriptEl ? transcriptEl.querySelectorAll("details") : []) {
      details.open = open
    }
    if (!foldAllEl) return
    foldAllEl.textContent = open ? "Close all details" : "Open all details"
    foldAllEl.setAttribute("aria-expanded", String(open))
  }

  foldAllEl?.addEventListener("click", () => setFolds(!foldAll))

  // The thread of frames is dropped when the reply is stopped — a barge-in
  // (TURN-4), the page's own stop — and not when a turn ends (XPORT-10): what
  // is queued is the lead the server wrote the frames with, and playing it out
  // is what makes a reply's audio continuous.
  const stopPlayback = () => {
    for (const source of sources) {
      try {
        source.stop()
      } catch (_error) {
        /* already ended */
      }
    }
    sources = []
    nextPlayTime = 0
  }

  // The context a reply plays through is not the capture's: a message typed
  // with the microphone off is answered in speech too, so it is made again
  // where stopping the capture took it away (XPORT-17). A context the browser
  // will not run yet is resumed, which the page's own click or keystroke allows.
  const ensureContext = () => {
    if (ctx && ctx.state !== "closed") return ctx

    try {
      ctx = new AudioContext({sampleRate: SAMPLE_RATE})
    } catch (_error) {
      ctx = new AudioContext()
    }

    return ctx
  }

  // Audio out (XPORT-3, XPORT-10): a frame is scheduled where the one before it
  // ended, so frames the server wrote a frame interval apart land back to back,
  // and the schedule falls back on the clock only when they have fallen behind
  // it — a gap between two frames is then what a server writing them too slowly
  // sounds like (XPORT-9).
  const play = (buffer) => {
    const context = ensureContext()
    if (context.state !== "running") context.resume().catch(() => {})

    const pcm = new Int16Array(buffer)
    const audio = context.createBuffer(1, pcm.length, SAMPLE_RATE)
    const channel = audio.getChannelData(0)
    for (let i = 0; i < pcm.length; i++) channel[i] = pcm[i] / 32768

    const source = context.createBufferSource()
    source.buffer = audio
    source.connect(context.destination)
    source.onended = () => {
      sources = sources.filter((s) => s !== source)
      // Every frame has played: the thread is over, and the next run of them —
      // the next clause of the reply — starts its own at the clock.
      if (sources.length === 0) nextPlayTime = 0
    }

    const now = context.currentTime
    if (nextPlayTime < now) nextPlayTime = now
    source.start(nextPlayTime)
    nextPlayTime += audio.duration
    sources.push(source)
  }

  const onMessage = (event) => {
    if (typeof event.data !== "string") {
      play(event.data)
      return
    }

    let message
    try {
      message = JSON.parse(event.data)
    } catch (_error) {
      return
    }

    switch (message.type) {
      case "started":
        // The session this call is in, which is the one the page already showed
        // or the one the call began: the address is put in step with it, so a
        // reload comes back to this conversation rather than to the list
        // (SESS-11, SESS-16).
        if (message.session_id) {
          root.dataset.session = message.session_id
          if (window.location.pathname !== `/sessions/${message.session_id}`) {
            window.history.replaceState(null, "", `/sessions/${message.session_id}`)
          }
        }
        break
      case "request":
        appendRequest(message)
        break
      case "log":
        appendLog(message)
        break
      case "state":
        setState(message.state)
        break
      case "interrupted":
        stopPlayback()
        openTurn = null
        break
      case "partial":
        showTurn(message.transcript ? `${message.transcript}…` : "…")
        break
      case "final":
        showTurn(message.transcript || "(speaking)")
        break
      case "reply":
        growReply(message.text)
        break
      case "reasoning":
        growReasoning(message.text)
        break
      case "timing":
        timingEl.textContent =
          message.first_audio_ms === null ? "" : `${message.first_audio_ms} ms to first audio`
        break
      case "error":
        notice(`error: ${message.error}`)
        break
      case "call_end":
        notice(`the call ended (${message.reason})`)
        break
      default:
        break
    }
  }

  // XPORT-17: the call is the socket's and the microphone is a switch on it, so
  // a message typed with the microphone off opens the same call, and stopping
  // the capture does not end it. A new socket is a new call, and the pane starts
  // empty with it — what the session said earlier is the page's own (SESS-12).
  const connect = () => {
    if (ws && ws.readyState <= WebSocket.OPEN) return

    clearConversation()

    const protocol = location.protocol === "https:" ? "wss:" : "ws:"
    ws = new WebSocket(`${protocol}//${location.host}/call`)
    ws.binaryType = "arraybuffer"

    // The session this call continues, from the page it was opened on: the one
    // the page shows, or none — and the server answers with the session the call
    // is in (SESS-10, SESS-11, XPORT-4).
    ws.onopen = () => {
      ws.send(JSON.stringify({type: "start", session_id: root.dataset.session || null}))
      for (const message of pending.splice(0)) ws.send(message)
    }
    ws.onmessage = onMessage

    // XPORT-18: a call that ends of itself closes its socket. A capture still
    // running then has nothing to send to, so it is taken down with it rather
    // than left looking live.
    ws.onclose = () => {
      ws = null
      pending = []
      stopPlayback()
      setState("idle")
      if (!running) return notice("(socket closed)")
      notice("the call ended, so the microphone is off — press the button to start again")
      stop().catch(() => {})
    }
  }

  // A frame for the call: sent at once when the socket is open, held until it
  // is while the page is still dialling.
  const send = (message) => {
    connect()
    const frame = JSON.stringify(message)
    if (ws.readyState === WebSocket.OPEN) ws.send(frame)
    else pending.push(frame)
  }

  // XPORT-16: what the user typed is the turn's transcript, so the page shows it
  // in the conversation as it shows speech, and the call answers it whether or
  // not the microphone is on (TURN-19).
  const sendText = (text) => {
    // The socket first: a new one is a new call and an empty pane, so the
    // message is shown after it rather than wiped with the call before it.
    connect()
    showTurn(text)
    send({type: "text", text})
  }

  // What the browser reports about the APIs capture needs. A phone has no
  // devtools to ask, so a page that cannot capture says which capability is
  // missing rather than only the property that happened to be undefined.
  const capabilities = () =>
    [
      `secure context: ${window.isSecureContext}`,
      `microphone API: ${typeof navigator.mediaDevices}`,
      `AudioWorklet: ${typeof window.AudioWorklet}`,
      `audioWorklet: ${ctx ? typeof ctx.audioWorklet : "no context yet"}`,
      `script processor: ${ctx ? "createScriptProcessor" in ctx : "no context yet"}`,
      `user agent: ${navigator.userAgent}`,
    ].join("; ")

  const cannotCapture = async (what) => {
    notice(`cannot capture audio: ${what} — ${capabilities()}`)
    await stop()
  }

  const start = async () => {
    // Capture needs a secure context (https, or http on localhost): without one
    // the microphone API is absent and there is no AudioWorklet to load.
    if (!window.isSecureContext)
      return cannotCapture("this page is not a secure context (https, or http on localhost)")

    if (!navigator.mediaDevices?.getUserMedia)
      return cannotCapture("this browser exposes no microphone API")

    // Ask for the transport's own rate: the browser's resampler converts the
    // microphone to 16 kHz (XPORT-7) and the playback buffers are already at
    // the context's rate. A browser that refuses the option falls back to the
    // device's rate, and the worklet low-passes on the way down.
    ctx = ensureContext()

    // XPORT-12: a context can stay suspended where the page is embedded — a
    // frame in an installed app on a phone — while `getUserMedia` and the worklet
    // both succeed, and then nothing ever pulls the worklet: the capture posts no
    // frames and the page looks like a call that hears nothing. Resume it while
    // this click still counts as the gesture that asked for capture, and refuse
    // to start on a context that will not run.
    await ctx.resume().catch(() => {})
    if (ctx.state !== "running")
      return cannotCapture(`the audio context is ${ctx.state}, so the capture would post nothing`)

    // XPORT-15: a phone takes an audio context away — another app wants the
    // audio session, the app goes to the background — and the capture stops
    // without a word. Say what the context is doing and try to bring it back.
    ctx.onstatechange = () => {
      const state = ctx ? ctx.state : "gone"
      if (!running) return
      notice(`the audio context is ${state}`)
      if (state === "running") return
      const back = () => {
        if (running && ctx && ctx.state !== "running")
          notice(`the audio context is ${ctx.state}, so the capture is not running`)
      }
      ctx.resume().then(back).catch(back)
    }

    if (!ctx.audioWorklet) return cannotCapture("this browser has no AudioWorklet")

    try {
      await ctx.audioWorklet.addModule(WORKLET_URL)
    } catch (error) {
      return cannotCapture(`the capture worklet ${WORKLET_URL} did not load (${error.message})`)
    }

    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: true,
        noiseSuppression: true,
        channelCount: 1,
      },
      video: false,
    })

    // XPORT-11: a constraint is a request, and what the browser did with it is
    // only in the track's settings. A page whose echo cancellation did not come
    // on plays the assistant's own voice back into the detector, so the user is
    // told in the log rather than left with a call that answers itself.
    const applied = stream.getAudioTracks()[0]?.getSettings?.() || {}
    notice(
      applied.echoCancellation
        ? "the microphone cancels echo, as asked"
        : "this browser did not turn on echo cancellation: the assistant can hear itself — use a headset, or check the microphone settings for this site",
    )

    const source = ctx.createMediaStreamSource(stream)
    // One output, muted: a worklet with no outputs is not guaranteed to be
    // pulled by every browser, and an unpulled one posts no frames at all.
    worklet = new AudioWorkletNode(ctx, "pcm-capture", {
      numberOfInputs: 1,
      numberOfOutputs: 1,
      processorOptions: {sampleRate: SAMPLE_RATE, frameSamples: FRAME_SAMPLES},
    })
    mute = ctx.createGain()
    mute.gain.value = 0
    worklet.connect(mute).connect(ctx.destination)

    connect()

    worklet.port.onmessage = (event) => {
      frames++
      lastFrameAt = Date.now()
      quietSaid = false
      const pcm = new Int16Array(event.data)
      let sum = 0
      for (let i = 0; i < pcm.length; i++) sum += (pcm[i] / 32768) ** 2
      const rms = Math.sqrt(sum / pcm.length)
      levelEl.style.width = `${Math.min(100, Math.round(rms * 400))}%`
      if (ws && ws.readyState === WebSocket.OPEN) ws.send(event.data)
    }

    source.connect(worklet)
    running = true

    // XPORT-13, XPORT-14: a capture that runs but carries nothing — a muted
    // track, a context that went to sleep — looks exactly like a working one:
    // the button says Stop and no audio ever leaves. Watch for frames, and say
    // once per run of silence which of the two it is rather than leave the
    // level meter flat.
    frames = 0
    lastFrameAt = Date.now()
    quietSaid = false
    clearInterval(frameWatch)
    frameWatch = setInterval(() => {
      if (!running || quietSaid) return
      if (Date.now() - lastFrameAt < 1000) return
      quietSaid = true
      const track = stream && stream.getAudioTracks()[0]
      notice(
        `no audio frames for a second — context ${ctx ? ctx.state : "gone"}, track ${
          track ? (track.muted ? "muted" : "live") : "gone"
        }; check the microphone for this site`,
      )
    }, 250)
    button.textContent = "Stop"
  }

  const stop = async () => {
    running = false
    clearInterval(frameWatch)
    frameWatch = null
    frames = 0
    // XPORT-17: the call is the socket's, so this stops the capture and nothing
    // else; a message typed after it is still the same conversation.
    if (worklet) worklet.port.onmessage = null
    if (ctx) ctx.onstatechange = null
    if (mute) mute.disconnect()
    if (stream) for (const track of stream.getTracks()) track.stop()
    if (ctx) await ctx.close()
    stream = null
    worklet = null
    mute = null
    ctx = null
    levelEl.style.width = "0%"
    setState("idle")
    button.textContent = "Enable microphone"
  }

  button.addEventListener("click", async () => {
    try {
      if (running) await stop()
      else await start()
    } catch (error) {
      notice(`error: ${error.message}`)
      await stop()
    }
  })

  // The text box is the page's other way into the call (SESS-17): Enter sends,
  // and a message typed with the microphone off is what opens the call.
  textForm?.addEventListener("submit", (event) => {
    event.preventDefault()
    const text = (textInput?.value || "").trim()
    if (!text) return
    sendText(text)
    if (textInput) textInput.value = ""
  })
}
