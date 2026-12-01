// The lab's trace (LAB-19 … LAB-31).
//
// One lab page — the trace page — reads its call rather than a product of it
// (LAB-18, LAB-19): every event the call and the stages it runs emit, on one
// timeline, with the raw input the detector was fed beside it. An entry is a
// log line the server already sent (LOG-5, LOG-8, LOG-9), and a level sample is
// one control message per `:trace_sample_ms` of audio (LAB-24, LAB-25). What
// this file does is keep them in order and draw them — a lane per source, the
// call's states as bands behind the lanes, the rows, and the figures of the
// entry that is selected.
//
// A speech-to-text request can also be heard: the stage's buffer only grows, so
// what a request was given is the first `audio_ms` of its utterance's capture,
// which the page is sent anyway (LAB-13, LAB-30, LAB-31). The capture is kept
// here by utterance number and a request's row plays its own share of it — no
// second copy of the audio crosses the socket for it.

const MAX_LEVEL = 0.4 // the meter's full height: what a room reaches at a shout
const LANES = ["input", "detector", "stt", "llm", "tts", "call"]
const LABEL_PX = 88 // the lane's label column: the tracks all start here

// One lane per source (LOG-8), and what a lane's entries are.
const LANE = {
  input: {hint: "the frames as they arrive", chip: "", label: "text-sky-700"},
  detector: {hint: "onset · end · barge-in", chip: "border-amber-400 bg-amber-100 text-amber-800", label: "text-amber-700"},
  stt: {hint: "open · request · hypothesis", chip: "border-green-500 bg-green-100 text-green-800", label: "text-green-700"},
  llm: {hint: "request · delta · clause · tool", chip: "border-slate-400 bg-slate-100 text-slate-700", label: "text-slate-600"},
  tts: {hint: "clause · bytes · first audio", chip: "border-violet-400 bg-violet-100 text-violet-800", label: "text-violet-700"},
  call: {hint: "state · timing · error", chip: "border-slate-400 bg-slate-100 text-slate-700", label: "text-slate-600"},
}

// A source, as a person reads it (LOG-8).
const SOURCE = {detector: "detector", stt: "speech to text", llm: "the model", tts: "the voice", call: "the call"}

// The call's states, as the bands behind the lanes (LAB-21).
const BAND = {idle: "bg-base-300/50", listening: "bg-success/15", thinking: "bg-warning/15", speaking: "bg-info/15"}

const el = (tag, className) => {
  const node = document.createElement(tag)
  if (className) node.className = className
  return node
}

const pct = (value, end) => `${Math.max(0, Math.min(100, (value / end) * 100))}%`

// A figure as a person reads it: a whole number with its thousands marked.
const show = (value) =>
  typeof value === "number" && Number.isInteger(value) ? value.toLocaleString("en-GB") : String(value)

export function mountTrace(root, {play} = {}) {
  if (!root) return null

  // The numbers the page draws with are the server's — how many level samples it
  // keeps (LAB-26), how much audio one covers (LAB-24), and the two thresholds
  // the detector's onset and end were decided against (LAB-23).
  const cap = Number(root.dataset.samples) || 500
  const sampleMs = Number(root.dataset.sampleMs) || 100
  const speechThreshold = Number(root.dataset.speechThreshold) || 0.045
  const endThreshold = Number(root.dataset.endThreshold) || 0.02
  const linesCap = Number(document.getElementById("lab-log")?.dataset.lines) || 500

  const lanesEl = document.getElementById("lab-trace-lanes")
  const rawEl = document.getElementById("lab-trace-raw")
  const rowsEl = document.getElementById("lab-trace-rows")
  const detailEl = document.getElementById("lab-trace-detail")
  const statusEl = document.getElementById("lab-trace-status")
  const holdEl = document.getElementById("lab-trace-hold")
  const followEl = document.getElementById("lab-trace-follow")
  const clearEl = document.getElementById("lab-trace-clear")
  const saveEl = document.getElementById("lab-trace-save")

  let entries = [] // one per log line the call sent, oldest first (LAB-20)
  let levels = [] // one per `:trace_sample_ms` of inbound audio (LAB-24)
  let captures = new Map() // utterance number → the audio it was fed (LAB-30)
  let following = true // held still, the trace is not redrawn (LAB-27)
  let selected = null

  const lastAt = () =>
    Math.max(
      entries.length ? entries[entries.length - 1].at : 0,
      levels.length ? levels[levels.length - 1].at + sampleMs : 0,
      1
    )

  // The timeline's own length: what has happened, with a little room after it.
  const span = () => lastAt() * 1.04

  // A log line, as the trace keeps it: the time it happened at, the source it
  // came from and the figures it carries (LOG-8, LOG-9). A line the page itself
  // made — a notice — has no time and is not the call's event.
  const addEntry = (message) => {
    if (message.at === null || message.at === undefined) return
    entries.push({
      at: message.at,
      source: message.source || "call",
      kind: message.kind,
      text: message.text,
      figures: message.figures || {},
    })
    if (entries.length > linesCap) entries = entries.slice(-linesCap)
    if (following) render()
  }

  // One sample per `:trace_sample_ms` of the frames the call was fed: the
  // loudest level of the frames it covers and how many they are (LAB-24). The
  // page keeps the last `:trace_samples` of them (LAB-26).
  const addLevels = (message) => {
    for (const sample of message.samples || []) {
      levels.push({at: sample.at, level: sample.level, frames: sample.frames})
    }
    if (levels.length > cap) levels = levels.slice(-cap)
    if (following) render()
  }

  // The audio speech to text was fed for one utterance, as the page was given
  // it when the utterance ended (LAB-13, LAB-30).
  const addCapture = (section) => {
    captures.set(section.utterance ?? 0, section)
  }

  // What one request was given: the first `audio_ms` of its utterance's capture,
  // which is the buffer the stage held when it asked (PROV-2, LAB-31). A request
  // carries a length and an utterance only if it was made with audio, and an
  // utterance whose capture the page never got — a barge-in replaced it — has
  // nothing to play.
  const requestAudio = (entry) => {
    const ms = entry.figures.audio_ms
    const capture = entry.figures.utterance === undefined ? null : captures.get(entry.figures.utterance)
    if (typeof ms !== "number" || !capture) return null

    const held = Math.min(ms, capture.ms)
    const samples = Math.round((held / 1000) * capture.sampleRate)
    if (samples <= 0) return null

    return {pcm: capture.pcm.slice(0, samples), sampleRate: capture.sampleRate, ms: held}
  }

  // A request's own play button, and only a request's: it is the click that
  // plays it, never its arrival (LAB-16, LAB-31).
  const playButton = (entry, className) => {
    const audio = requestAudio(entry)
    if (!audio || !play) return null

    const button = el("button", className)
    button.type = "button"
    button.textContent = "▶"
    button.title = `play the ${audio.ms} ms this request was given`
    button.addEventListener("click", (event) => {
      event.stopPropagation() // the row's own click is what selects it
      play(audio)
    })
    return button
  }

  const reset = () => {
    entries = []
    levels = []
    captures = new Map()
    selected = null
    render()
  }

  // The call's states as bands: one from the entry that entered a state to the
  // entry that left it (LAB-21).
  const stateBands = (end) => {
    const states = entries.filter((entry) => entry.source === "call" && entry.kind === "state")
    return states.map((entry, index) => ({
      state: entry.figures.to,
      from: entry.at,
      to: index + 1 < states.length ? states[index + 1].at : end,
    }))
  }

  const render = () => {
    renderLanes()
    renderRaw()
    renderRows()
    renderDetail()
    if (statusEl) {
      statusEl.textContent =
        `${following ? "following" : "held still"} · ${entries.length} entries · ` +
        `${levels.length} samples${levels.length >= cap ? " (the oldest dropped)" : ""}`
    }
    if (holdEl) holdEl.className = `btn btn-xs${following ? "" : " btn-active"}`
    if (followEl) followEl.className = `btn btn-xs${following ? " btn-active" : ""}`
  }

  // The timeline: one lane per source and one for the raw input, each entry at
  // the time it happened, with the call's states behind them (LAB-21, LAB-23).
  const renderLanes = () => {
    if (!lanesEl) return
    const end = span()
    lanesEl.textContent = ""

    const wrap = el("div", "relative")
    const bands = el("div", "absolute top-0 bottom-0 overflow-hidden rounded-box")
    bands.style.left = `${LABEL_PX}px`
    bands.style.right = "0"
    for (const band of stateBands(end)) {
      const piece = el("div", `absolute top-0 bottom-0 ${BAND[band.state] || "bg-base-300/30"}`)
      piece.style.left = pct(band.from, end)
      piece.style.width = pct(band.to - band.from, end)
      const name = el("span", "absolute top-0 left-1 text-[10px] tracking-wide uppercase text-base-content/40")
      name.textContent = band.state
      piece.append(name)
      bands.append(piece)
    }
    wrap.append(bands)

    const stack = el("div", "relative space-y-1")
    for (const lane of LANES) stack.append(laneRow(lane, end))
    wrap.append(stack)
    lanesEl.append(wrap)
  }

  const laneRow = (lane, end) => {
    const row = el("div", "flex items-center gap-2")

    const label = el("div", `w-20 shrink-0 text-right font-mono text-xs ${LANE[lane].label}`)
    label.textContent = lane
    const hint = el("span", "block text-[10px] font-sans text-base-content/40")
    hint.textContent = LANE[lane].hint
    label.append(hint)

    const track = el("div", "relative h-9 flex-1 overflow-hidden rounded-box bg-base-100/40")
    if (lane === "input") rawBars(track, end)
    else laneChips(track, lane, end)

    row.append(label, track)
    return row
  }

  // A lane's entries, oldest first, each where it happened: a chip is as wide as
  // the text needs and drops to the lane's second row rather than sitting on the
  // entry before it.
  const laneChips = (track, lane, end) => {
    const trackPx = Math.max(240, (lanesEl.clientWidth || 800) - LABEL_PX)
    const free = [-Infinity, -Infinity]

    for (const entry of entries) {
      if (entry.source !== lane) continue
      const text = entry.text ? `${entry.kind} ${entry.text}` : entry.kind
      const widthPct = Math.min(60, ((10 + 5.2 * text.length) / trackPx) * 100)
      const left = (entry.at / end) * 100
      const row = free[0] + 1 <= left ? 0 : free[1] + 1 <= left ? 1 : 0
      free[row] = left + widthPct

      const chip = el(
        "span",
        `absolute truncate rounded border px-1 text-[10px] leading-4 ${LANE[lane].chip}`
      )
      chip.textContent = text
      chip.title = text
      chip.style.left = pct(entry.at, end)
      chip.style.top = row === 0 ? "1px" : "1.25rem"
      chip.style.width = `${widthPct}%`
      track.append(chip)
    }
  }

  // The raw input, drawn against the detector's two thresholds (LAB-23): the
  // level of each sample, and where the onset and the end were decided.
  const rawBars = (track, end) => {
    for (const [value, colour] of [
      [speechThreshold, "border-amber-500"],
      [endThreshold, "border-green-600"],
    ]) {
      const threshold = el("div", `absolute left-0 right-0 border-t border-dashed ${colour}`)
      threshold.style.bottom = `${Math.min(100, (value / MAX_LEVEL) * 100)}%`
      track.append(threshold)
    }

    for (const sample of levels) {
      const bar = el("div", "absolute bottom-0 bg-sky-500/70")
      bar.style.left = pct(sample.at, end)
      bar.style.width = pct(sampleMs, end)
      bar.style.height = `${Math.min(100, (sample.level / MAX_LEVEL) * 100)}%`
      bar.title = `${sample.at} ms · level ${sample.level.toFixed(3)} · ${sample.frames} frames`
      track.append(bar)
    }
  }

  // The raw input, on its own, at the foot of the timeline: the same samples
  // against the same thresholds, with room to read them.
  const renderRaw = () => {
    if (!rawEl) return
    const end = span()
    rawEl.textContent = ""

    const row = el("div", "flex items-center gap-2")
    const label = el("div", "w-20 shrink-0 text-right font-mono text-xs text-sky-700")
    label.textContent = "level"
    const hint = el("span", "block text-[10px] font-sans text-base-content/40")
    hint.textContent = `${sampleMs} ms a sample`
    label.append(hint)

    const track = el("div", "relative h-16 flex-1 overflow-hidden rounded-box bg-base-100/40")
    rawBars(track, end)

    const note = el("span", "absolute top-0 left-1 text-[10px] text-base-content/40")
    note.textContent = `speech_threshold ${speechThreshold} · end_threshold ${endThreshold}`
    track.append(note)

    row.append(label, track)
    rawEl.append(row)
  }

  const figuresLine = (figures) => Object.values(figures).map(show).join(" · ")

  // The same entries as the log pane, as rows: newest last, with the time, the
  // source, the kind and the figures each line carries (LAB-22).
  const renderRows = () => {
    if (!rowsEl) return
    rowsEl.textContent = ""

    const head = el("thead")
    const headRow = el("tr")
    for (const name of ["time", "source", "kind", "figures"]) {
      const th = el("th", "text-base-content/40")
      th.textContent = name
      headRow.append(th)
    }
    head.append(headRow)
    rowsEl.append(head)

    const body = el("tbody")
    entries.forEach((entry, index) => {
      const tr = el("tr", `cursor-pointer hover:bg-base-300/50${selected === index ? " bg-base-300/70" : ""}`)
      for (const cell of [
        `${entry.at} ms`,
        SOURCE[entry.source] || entry.source,
        entry.kind,
      ]) {
        const td = el("td")
        td.textContent = cell
        tr.append(td)
      }
      const figures = el("td", "flex items-center gap-2")
      const said = el("span")
      said.textContent = figuresLine(entry.figures)
      figures.append(said)
      const button = playButton(entry, "btn btn-xs")
      if (button) figures.append(button)
      tr.append(figures)
      tr.addEventListener("click", () => {
        selected = index
        renderRows()
        renderDetail()
      })
      body.append(tr)
    })
    rowsEl.append(body)
  }

  // Every figure the selected entry carries (LAB-22, LOG-9).
  const renderDetail = () => {
    if (!detailEl) return
    detailEl.textContent = ""

    const entry = selected === null ? null : entries[selected]
    if (!entry) {
      const hint = el("p", "text-base-content/40")
      hint.textContent = "select a row to see every figure of that event"
      detailEl.append(hint)
      return
    }

    const rows = [
      ["time", `${entry.at} ms`],
      ["source", SOURCE[entry.source] || entry.source],
      ["kind", entry.kind],
      ["text", entry.text],
      ...Object.entries(entry.figures).map(([key, value]) => [key, show(value)]),
    ]
    for (const [key, value] of rows) {
      const row = el("div", "flex gap-2")
      const name = el("span", "w-24 shrink-0 text-base-content/40")
      name.textContent = key
      const said = el("span", "flex-1 break-words")
      said.textContent = value === null || value === undefined ? "—" : value
      row.append(name, said)
      detailEl.append(row)
    }

    // And, for a request, the audio it was given, to hear (LAB-31).
    const audio = requestAudio(entry)
    const button = playButton(entry, "btn btn-xs")
    if (audio && button) {
      const row = el("div", "flex items-center gap-2")
      const name = el("span", "w-24 shrink-0 text-base-content/40")
      name.textContent = "audio"
      const said = el("span", "flex-1 break-words text-base-content/60")
      said.textContent = `${audio.ms} ms of utterance ${entry.figures.utterance}'s capture`
      button.textContent = "▶ play this request's audio"
      row.append(name, said, button)
      detailEl.append(row)
    }
  }

  if (holdEl)
    holdEl.addEventListener("click", () => {
      following = false
      render()
    })

  if (followEl)
    followEl.addEventListener("click", () => {
      following = true
      render()
    })

  if (clearEl)
    clearEl.addEventListener("click", () => {
      reset()
    })

  // The trace as a file of its own (LAB-28): the events and the raw input, so a
  // call that behaved strangely can be kept and looked at again.
  if (saveEl)
    saveEl.addEventListener("click", () => {
      const blob = new Blob([JSON.stringify({entries, levels}, null, 2)], {type: "application/json"})
      const url = URL.createObjectURL(blob)
      const link = document.createElement("a")
      link.href = url
      link.download = `trace-${Date.now()}.json`
      link.click()
      URL.revokeObjectURL(url)
    })

  render()

  return {addEntry, addLevels, addCapture, reset}
}
