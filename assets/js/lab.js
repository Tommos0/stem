// The stage lab's client (LAB-1, LAB-3, LAB-4, LAB-5, LAB-9).
//
// A lab page runs a subset of the pipeline's stages, and for everything two
// pages share this is the call page's client: one WebSocket, binary frames of
// PCM16 16 kHz mono both ways (XPORT-2, XPORT-3), a JSON control channel beside
// them, and the call's own log (LOG-5, LOG-6).
//
// Two things are the page's own. Its input (LAB-3): a page whose first stage is
// detection captures the microphone through the same worklet the call page uses
// (XPORT-7), and a page that starts at the model or the voice takes a text box.
// Its audio (LAB-4): only a page that runs synthesis is written a frame, and it
// plays through an <audio> element fed by a MediaStreamAudioDestinationNode so
// the page's own volume control works.
//
// Nothing here resamples. The capture asks its AudioContext for the transport's
// own rate and the playback builds a buffer at that rate, letting the context
// resample it up to the device's — a 16 kHz frame played at the context's rate
// is what made the legacy app's voice sound wrong.

const SAMPLE_RATE = 16000
const FRAME_SAMPLES = 320 // 20 ms: the VAD's frame (XPORT-2)
const WORKLET_URL = "/js/pcm-worklet.js?v=2" // bump when the worklet's DSP changes

export function mountLab() {
  const root = document.getElementById("lab")
  if (!root) return

  // The page, as the server wrote it into the element (LAB-1, LAB-3): its
  // stages, its input, and the socket it dials. The stages are not the client's
  // to change — the socket is mounted per page and the server starts the call
  // with its own stages.
  const page = {
    id: root.dataset.page,
    stages: (root.dataset.stages || "").split(",").filter(Boolean),
    input: root.dataset.input,
    socket: root.dataset.socket,
  }
  const runs = (stage) => page.stages.includes(stage)

  const button = document.getElementById("lab-mic")
  const textInput = document.getElementById("lab-text")
  const sendButton = document.getElementById("lab-send")
  const stateEl = document.getElementById("lab-state")
  const timingEl = document.getElementById("lab-timing")
  const levelEl = document.getElementById("lab-level")
  const outputEl = document.getElementById("lab-output")
  const audioEl = document.getElementById("lab-audio")
  const logEl = document.getElementById("lab-log")

  let ws = null
  let ctx = null
  let stream = null
  let worklet = null
  let mute = null
  let player = null // the node the <audio> element plays
  let sources = []
  let nextPlayTime = 0
  let running = false
  let pending = [] // messages to send as soon as the socket is open

  const setState = (state) => {
    if (!stateEl) return
    stateEl.textContent = state
    stateEl.className =
      "badge " +
      ({idle: "badge-ghost", listening: "badge-success", thinking: "badge-warning", speaking: "badge-info"}[state] ||
        "badge-ghost")
  }

  // The call's own log, as the server sends it (LOG-5, LOG-6), with the page's
  // own notices marked as the page's.
  const LOG_LINES = Number(logEl?.dataset.lines) || 500
  let logLines = []

  const appendLog = (message) => {
    if (!logEl) return
    const line =
      message.at === null || message.at === undefined
        ? `     ${message.kind}  ${message.text}`
        : `${message.at} ms  ${message.kind}  ${message.text}`
    logLines.push(line)
    if (logLines.length > LOG_LINES) logLines = logLines.slice(-LOG_LINES)
    logEl.textContent = logLines.join("\n")
    logEl.scrollTop = logEl.scrollHeight
  }

  const notice = (text) => appendLog({at: null, kind: "page", text})

  // What the page produced (LAB-5): one line per thing a stage finished and one
  // line rewritten as the stage that is still writing grows — the hypothesis
  // while you speak, the reply as its deltas arrive — and nothing from a stage
  // the page does not run, because the socket is not sent it.
  let lines = []
  let openLine = null

  const renderLines = () => {
    if (!outputEl) return
    outputEl.textContent = (openLine === null ? lines : lines.concat([openLine])).join("\n")
    outputEl.scrollTop = outputEl.scrollHeight
  }

  const pushLine = (text) => {
    if (openLine !== null) lines.push(openLine)
    openLine = text
    renderLines()
  }

  const growLine = (who, text) => {
    if (openLine !== null && openLine.startsWith(`${who}: `)) openLine += text
    else pushLine(`${who}: ${text}`)
    renderLines()
  }

  const closeLine = () => {
    if (openLine !== null) lines.push(openLine)
    openLine = null
    renderLines()
  }

  const clearLines = () => {
    lines = []
    openLine = null
    renderLines()
  }

  // The thread of frames is dropped when the reply is stopped — a barge-in, the
  // page's own stop — and not when a turn ends (XPORT-10): what is queued is
  // the lead the server wrote the frames with, and playing it out is what makes
  // a reply's audio continuous.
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

  // Audio out (XPORT-3, LAB-4, XPORT-10): the frame is 16 kHz PCM16 and the
  // buffer is built at that rate, so the context resamples it to the device's
  // rather than the page playing it at a rate it was not recorded at. A frame
  // is scheduled where the one before it ended, so frames the server wrote a
  // frame interval apart land back to back, and the schedule falls back on the
  // clock only when they have fallen behind it (XPORT-9).
  const play = (buffer) => {
    if (!ctx) return
    const pcm = new Int16Array(buffer)
    const audio = ctx.createBuffer(1, pcm.length, SAMPLE_RATE)
    const channel = audio.getChannelData(0)
    for (let i = 0; i < pcm.length; i++) channel[i] = pcm[i] / 32768

    const source = ctx.createBufferSource()
    source.buffer = audio
    source.connect(player || ctx.destination)
    source.onended = () => {
      sources = sources.filter((s) => s !== source)
      // Every frame has played: the thread is over, and the next run of them —
      // the next clause of the reply — starts its own at the clock.
      if (sources.length === 0) nextPlayTime = 0
    }

    const now = ctx.currentTime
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
        logLines = []
        if (logEl) logEl.textContent = ""
        clearLines()
        break
      case "log":
        appendLog(message)
        showProduced(message)
        break
      case "state":
        setState(message.state)
        break
      case "partial":
        pushLine(`you: ${message.transcript ? `${message.transcript}…` : "…"}`)
        break
      case "final":
        pushLine(`you: ${message.transcript || "(speaking)"}`)
        closeLine()
        break
      case "reply":
        growLine("assistant", message.text)
        break
      case "interrupted":
        stopPlayback()
        closeLine()
        break
      case "timing":
        if (timingEl)
          timingEl.textContent =
            message.first_audio_ms === null ? "" : `${message.first_audio_ms} ms to first audio`
        break
      case "error":
        notice(`error: ${message.error}`)
        break
      case "stopped":
        setState("idle")
        break
      default:
        break
    }
  }

  // The detector's onsets and ends and the clauses a voice spoke are what the
  // page's last stage produced when nothing comes after them (LAB-5): the
  // detection page has no later stage, and a page that speaks shows what it
  // said.
  const showProduced = (message) => {
    if (message.kind === "speech" && !runs("stt") && !runs("llm")) pushLine(`speech: ${message.text}`)
    if (message.kind === "tts" && runs("tts")) pushLine(`voice: ${message.text}`)
  }

  // The choice the page is showing, taken when the call starts and applying to
  // the call it started (LAB-9): the next call reads the pickers again.
  const choices = () => {
    const chosen = {}
    for (const stage of page.stages) {
      const vendorEl = document.getElementById(`lab-vendor-${stage}`)
      const modelEl = document.getElementById(`lab-model-${stage}`)
      if (!vendorEl || !modelEl) continue
      const choice = {vendor: vendorEl.value, model: modelEl.value}
      const voiceEl = document.getElementById(`lab-voice-${stage}`)
      if (voiceEl) choice.voice = voiceEl.value
      chosen[stage] = choice
    }
    return chosen
  }

  const send = (message) => {
    if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(message))
    else pending.push(message)
  }

  const openSocket = () => {
    if (ws) return
    const chosen = choices()
    const protocol = location.protocol === "https:" ? "wss:" : "ws:"
    ws = new WebSocket(`${protocol}//${location.host}${page.socket}`)
    ws.binaryType = "arraybuffer"
    ws.onopen = () => {
      ws.send(JSON.stringify({type: "start", choices: chosen}))
      for (const message of pending) ws.send(JSON.stringify(message))
      pending = []
    }
    ws.onmessage = onMessage
    ws.onclose = () => {
      notice("(socket closed)")
      setState("idle")
      running = false
      if (button) button.textContent = "Enable microphone"
    }
  }

  // A player of its own, so the page's volume control and the browser's mute
  // work: the audio is mixed into a MediaStream the element plays.
  const openPlayer = async () => {
    if (!audioEl || !ctx.createMediaStreamDestination) return
    const destination = ctx.createMediaStreamDestination()
    audioEl.srcObject = destination.stream
    try {
      await audioEl.play()
      player = destination
    } catch (_error) {
      // The element would not start; play through the context instead so the
      // page still speaks, and say so rather than being silent.
      notice("the audio player would not start; playing through the audio context")
    }
  }

  // The microphone pages' capture (XPORT-7, LAB-3), the call page's own.
  const startCapture = async () => {
    if (!window.isSecureContext)
      return cannotCapture("this page is not a secure context (https, or http on localhost)")
    if (!navigator.mediaDevices?.getUserMedia) return cannotCapture("this browser exposes no microphone API")

    try {
      await ctx.audioWorklet.addModule(WORKLET_URL)
    } catch (error) {
      return cannotCapture(`the capture worklet ${WORKLET_URL} did not load (${error.message})`)
    }

    stream = await navigator.mediaDevices.getUserMedia({
      audio: {echoCancellation: true, noiseSuppression: true, channelCount: 1},
      video: false,
    })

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

    worklet.port.onmessage = (event) => {
      const pcm = new Int16Array(event.data)
      let sum = 0
      for (let i = 0; i < pcm.length; i++) sum += (pcm[i] / 32768) ** 2
      const rms = Math.sqrt(sum / pcm.length)
      if (levelEl) levelEl.style.width = `${Math.min(100, Math.round(rms * 400))}%`
      if (ws && ws.readyState === WebSocket.OPEN) ws.send(event.data)
    }

    source.connect(worklet)
  }

  const cannotCapture = async (what) => {
    notice(`cannot capture audio: ${what}`)
    await stop()
  }

  const start = async () => {
    // The context is created in the click that starts the call, which is the
    // gesture a browser needs before it will play anything.
    try {
      ctx = new AudioContext({sampleRate: SAMPLE_RATE})
    } catch (_error) {
      ctx = new AudioContext()
    }

    if (!ctx.audioWorklet && page.input === "microphone") return cannotCapture("this browser has no AudioWorklet")

    if (runs("tts")) await openPlayer()
    openSocket()
    if (page.input === "microphone") await startCapture()

    running = true
    if (button) button.textContent = "Stop"
  }

  const stop = async () => {
    running = false
    if (ws) {
      ws.send(JSON.stringify({type: "stop"}))
      ws.close()
      ws = null
    }
    pending = []
    stopPlayback()
    if (worklet) worklet.port.onmessage = null
    if (mute) mute.disconnect()
    if (stream) for (const track of stream.getTracks()) track.stop()
    if (audioEl) audioEl.srcObject = null
    if (ctx) await ctx.close()
    stream = null
    worklet = null
    mute = null
    player = null
    ctx = null
    if (levelEl) levelEl.style.width = "0%"
    setState("idle")
    if (button) button.textContent = "Enable microphone"
  }

  if (button) {
    button.addEventListener("click", async () => {
      try {
        if (running) await stop()
        else await start()
      } catch (error) {
        notice(`error: ${error.message}`)
        await stop()
      }
    })
  }

  if (textInput && sendButton) {
    const sendText = async () => {
      const text = textInput.value.trim()
      if (!text) return
      textInput.value = ""
      if (!ctx) await start()
      send({type: "text", text})
    }

    sendButton.addEventListener("click", sendText)
    textInput.addEventListener("keydown", (event) => {
      if (event.key === "Enter") sendText()
    })
  }
}
