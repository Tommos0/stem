// Capture worklet: the browser's own rate (usually 48 kHz, float) down to the
// transport's format — 16 kHz, mono, signed 16-bit little-endian — posted in
// 100 ms frames (XPORT-2, XPORT-7).
//
// A worklet rather than a ScriptProcessorNode: the deprecated one glitches and
// runs on the main thread, which is where the socket and the playback are.
class PCMCapture extends AudioWorkletProcessor {
  constructor(options) {
    super()
    const opts = (options && options.processorOptions) || {}
    this.targetRate = opts.sampleRate || 16000
    this.frameSamples = opts.frameSamples || 1600
    this.ratio = sampleRate / this.targetRate
    this.buf = []
    this.out = []
    this.pos = 0
  }

  process(inputs) {
    const input = inputs[0]
    if (!input || !input[0]) return true

    const channel = input[0]
    for (let i = 0; i < channel.length; i++) this.buf.push(channel[i])

    // Linear interpolation, then decimation: dropping samples instead would
    // alias the noise the anti-aliasing is meant to remove.
    while (this.pos < this.buf.length - 1) {
      const i0 = Math.floor(this.pos)
      const frac = this.pos - i0
      const sample = this.buf[i0] * (1 - frac) + this.buf[i0 + 1] * frac
      this.out.push(Math.max(-1, Math.min(1, sample)))
      this.pos += this.ratio

      if (this.out.length >= this.frameSamples) {
        const pcm = new Int16Array(this.frameSamples)
        for (let k = 0; k < this.frameSamples; k++) pcm[k] = Math.round(this.out[k] * 32767)
        this.port.postMessage(pcm.buffer, [pcm.buffer])
        this.out = []
      }
    }

    const consumed = Math.floor(this.pos)
    if (consumed > 0) {
      this.buf = this.buf.slice(consumed)
      this.pos -= consumed
    }

    return true
  }
}

registerProcessor("pcm-capture", PCMCapture)
