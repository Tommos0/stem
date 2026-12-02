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
  const logEl = document.getElementById("call-log")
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

  // The conversation pane (LOG-7): the user's turns and the assistant's reply,
  // and nothing else. A turn is one line, rewritten as it grows — a hypothesis
  // while you speak, the reply as its deltas arrive — and closed when the next
  // turn starts. No log line goes here: the call's own log has its own pane
  // below (LOG-5), and the page's notices are not the conversation either.
  let turns = []
  let openTurn = null

  const renderTurns = () => {
    if (!transcriptEl) return
    const lines = turns.map((turn) => `${turn.who}: ${turn.text}`)
    if (openTurn) lines.push(`${openTurn.who}: ${openTurn.text}`)
    transcriptEl.textContent = lines.join("\n")
  }

  const showTurn = (who, text) => {
    if (openTurn && openTurn.who === who) {
      openTurn.text = text
    } else {
      if (openTurn) turns.push(openTurn)
      openTurn = {who, text}
    }
    renderTurns()
  }

  // The reply arrives a delta at a time, so its line grows as it is written.
  const growTurn = (who, text) => {
    if (openTurn && openTurn.who === who) openTurn.text += text
    else showTurn(who, text)
    renderTurns()
  }

  const closeTurn = () => {
    if (openTurn) turns.push(openTurn)
    openTurn = null
    renderTurns()
  }

  const clearTurns = () => {
    turns = []
    openTurn = null
    renderTurns()
  }

  // The call's own log, as the server sends it (LOG-5, LOG-6): one line per
  // event, newest last and scrolled to, and the pane keeps only the most recent
  // LOG_LINES lines so a long call does not grow the page without bound.
  const LOG_LINES = Number(logEl?.dataset.lines) || 500
  let logLines = []

  const appendLog = (message) => {
    if (!logEl) return
    const line =
      message.at === null
        ? `     ${message.kind}  ${message.text}`
        : `${message.at} ms  ${message.kind}  ${message.text}`
    logLines.push(line)
    if (logLines.length > LOG_LINES) logLines = logLines.slice(-LOG_LINES)
    logEl.textContent = logLines.join("\n")
    logEl.scrollTop = logEl.scrollHeight
  }

  // A notice from the page itself — the microphone it could not open, the
  // socket that closed — which is neither the conversation (LOG-7) nor an event
  // of the call's. It goes to the log pane, marked as the page's own, and never
  // to the conversation.
  const notice = (text) => {
    appendLog({at: null, kind: "page", text})
  }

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
      case "log":
        appendLog(message)
        break
      case "state":
        setState(message.state)
        break
      case "interrupted":
        stopPlayback()
        closeTurn()
        break
      case "partial":
        showTurn("you", message.transcript ? `${message.transcript}…` : "…")
        break
      case "final":
        showTurn("you", message.transcript || "(speaking)")
        closeTurn()
        break
      case "reply":
        growTurn("assistant", message.text)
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

    clearTurns()
    logLines = []
    if (logEl) logEl.textContent = ""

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
    showTurn("you", text)
    closeTurn()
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
