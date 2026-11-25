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

  let ws = null
  let ctx = null
  let stream = null
  let worklet = null
  let mute = null
  let sources = []
  let nextPlayTime = 0
  let running = false

  const setState = (state) => {
    stateEl.textContent = state
    stateEl.className =
      "badge " +
      ({idle: "badge-ghost", listening: "badge-success", thinking: "badge-warning", speaking: "badge-info"}[state] ||
        "badge-ghost")
  }

  const log = (line) => {
    transcriptEl.textContent = line
  }

  // The call's own log, as the server sends it (LOG-5, LOG-6): one line per
  // event, newest last and scrolled to, and the pane keeps only the most recent
  // LOG_LINES lines so a long call does not grow the page without bound.
  const LOG_LINES = Number(logEl?.dataset.lines) || 500
  let logLines = []

  const appendLog = (message) => {
    if (!logEl) return
    logLines.push(`${message.at} ms  ${message.kind}  ${message.text}`)
    if (logLines.length > LOG_LINES) logLines = logLines.slice(-LOG_LINES)
    logEl.textContent = logLines.join("\n")
    logEl.scrollTop = logEl.scrollHeight
  }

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

  const play = (buffer) => {
    const pcm = new Int16Array(buffer)
    const audio = ctx.createBuffer(1, pcm.length, SAMPLE_RATE)
    const channel = audio.getChannelData(0)
    for (let i = 0; i < pcm.length; i++) channel[i] = pcm[i] / 32768

    const source = ctx.createBufferSource()
    source.buffer = audio
    source.connect(ctx.destination)
    source.onended = () => {
      sources = sources.filter((s) => s !== source)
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
        log("")
        break
      case "log":
        appendLog(message)
        break
      case "state":
        setState(message.state)
        if (message.state !== "speaking") stopPlayback()
        break
      case "interrupted":
        stopPlayback()
        log("(interrupted)")
        break
      case "partial":
        log(message.transcript ? `you: ${message.transcript}…` : "")
        break
      case "final":
        log(message.transcript ? `you: ${message.transcript}` : "you: (speaking)")
        break
      case "timing":
        timingEl.textContent =
          message.first_audio_ms === null ? "" : `${message.first_audio_ms} ms to first audio`
        break
      case "error":
        log(`error: ${message.error}`)
        break
      default:
        break
    }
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
    log(`cannot capture audio: ${what} — ${capabilities()}`)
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
    try {
      ctx = new AudioContext({sampleRate: SAMPLE_RATE})
    } catch (_error) {
      ctx = new AudioContext()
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

    const protocol = location.protocol === "https:" ? "wss:" : "ws:"
    ws = new WebSocket(`${protocol}//${location.host}/call`)
    ws.binaryType = "arraybuffer"

    worklet.port.onmessage = (event) => {
      const pcm = new Int16Array(event.data)
      let sum = 0
      for (let i = 0; i < pcm.length; i++) sum += (pcm[i] / 32768) ** 2
      const rms = Math.sqrt(sum / pcm.length)
      levelEl.style.width = `${Math.min(100, Math.round(rms * 400))}%`
      if (ws && ws.readyState === WebSocket.OPEN) ws.send(event.data)
    }

    ws.onopen = () => ws.send(JSON.stringify({type: "start"}))
    ws.onmessage = onMessage
    ws.onclose = () => {
      log("(socket closed)")
      setState("idle")
    }

    source.connect(worklet)
    running = true
    button.textContent = "Stop"
  }

  const stop = async () => {
    running = false
    if (ws) {
      ws.send(JSON.stringify({type: "stop"}))
      ws.close()
      ws = null
    }
    stopPlayback()
    if (worklet) worklet.port.onmessage = null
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
      log(`error: ${error.message}`)
      await stop()
    }
  })
}
