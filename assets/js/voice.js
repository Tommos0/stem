// The call page's client (XPORT-1 to XPORT-8, TURN-2).
//
// No LiveView: binary audio and JSON control go over one WebSocket, and this
// file owns the page's state display. Capture runs in an AudioWorklet
// (/js/pcm-worklet.js) which resamples to 16 kHz; playback builds an AudioBuffer
// at 16 kHz per frame and lets the AudioContext resample it back up.

const SAMPLE_RATE = 16000
const FRAME_SAMPLES = 1600 // 100 ms

export function mountCall() {
  const root = document.getElementById("call")
  if (!root) return

  const button = document.getElementById("call-mic")
  const stateEl = document.getElementById("call-state")
  const levelEl = document.getElementById("call-level")
  const timingEl = document.getElementById("call-timing")
  const transcriptEl = document.getElementById("call-transcript")

  let ws = null
  let ctx = null
  let stream = null
  let worklet = null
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
        log("")
        break
      case "state":
        setState(message.state)
        if (message.state !== "speaking") stopPlayback()
        break
      case "interrupted":
        stopPlayback()
        log("(interrupted)")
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

  const start = async () => {
    ctx = new AudioContext()
    await ctx.audioWorklet.addModule("/js/pcm-worklet.js")

    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: true,
        noiseSuppression: true,
        channelCount: 1,
      },
      video: false,
    })

    const source = ctx.createMediaStreamSource(stream)
    worklet = new AudioWorkletNode(ctx, "pcm-capture", {
      numberOfInputs: 1,
      numberOfOutputs: 0,
      processorOptions: {sampleRate: SAMPLE_RATE, frameSamples: FRAME_SAMPLES},
    })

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
    if (stream) for (const track of stream.getTracks()) track.stop()
    if (ctx) await ctx.close()
    stream = null
    worklet = null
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
