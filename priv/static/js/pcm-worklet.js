// Capture worklet: the browser's own rate (usually 48 kHz, float) down to the
// transport's format — 16 kHz, mono, signed 16-bit little-endian — posted in
// frames of `frameSamples` (XPORT-2, XPORT-7).
//
// A worklet rather than a ScriptProcessorNode: the deprecated one glitches and
// runs on the main thread, which is where the socket and the playback are.
//
// The page asks for a 16 kHz AudioContext, so the browser's own resampler does
// the rate conversion and `ratio` is 1 here. When a browser ignores that (or
// the device forces a rate we cannot request) we do it ourselves, and never by
// dropping samples: decimating 48 kHz to 16 kHz that way folds every 8–24 kHz
// component back into the speech band as a loud metal buzz, which is what
// "the sound is garbled" sounds like. Instead a Blackman-windowed sinc
// low-pass at 0.875 of the target's Nyquist runs at the input rate, its output
// is read at fractional positions, and the result is 16 kHz.
function designTaps(inputRate, targetRate, taps) {
  const fc = (0.875 * (targetRate / 2)) / inputRate // normalised to the input rate
  const h = []
  let sum = 0
  for (let i = 0; i < taps; i++) {
    const m = i - (taps - 1) / 2
    const sinc = m === 0 ? 2 * fc : Math.sin(2 * Math.PI * fc * m) / (Math.PI * m)
    const w =
      0.42 -
      0.5 * Math.cos((2 * Math.PI * i) / (taps - 1)) +
      0.08 * Math.cos((4 * Math.PI * i) / (taps - 1))
    h.push(sinc * w)
    sum += sinc * w
  }
  return Float32Array.from(h, (v) => v / sum)
}

const TAPS = 47 // about 74 dB of alias rejection; 750k multiply-adds a second

class PCMCapture extends AudioWorkletProcessor {
  constructor(options) {
    super()
    const opts = (options && options.processorOptions) || {}
    this.targetRate = opts.sampleRate || 16000
    this.frameSamples = opts.frameSamples || 320
    this.ratio = sampleRate / this.targetRate

    this.filter = this.ratio > 1.01 ? designTaps(sampleRate, this.targetRate, TAPS) : null
    this.half = this.filter ? (this.filter.length - 1) / 2 : 0

    this.buf = new Float32Array(0) // input history around the read position
    this.pos = this.half // fractional read position in this.buf
    this.out = new Int16Array(this.frameSamples)
    this.outLength = 0
  }

  process(inputs) {
    const input = inputs[0]
    if (!input || !input[0]) return true

    const channel = input[0]
    const merged = new Float32Array(this.buf.length + channel.length)
    merged.set(this.buf)
    merged.set(channel, this.buf.length)
    this.buf = merged

    // Leave `half` samples of look-ahead for the filter's right side, and one
    // more for the interpolation: reading past the buffer gives `undefined`,
    // and `0 * NaN` is `NaN`, which quantises to a silent sample — a click
    // every render block.
    const limit = this.buf.length - 2 - this.half

    while (this.pos <= limit) {
      const i0 = Math.floor(this.pos)
      const frac = this.pos - i0
      let sample

      if (this.filter) {
        sample = 0
        for (let k = 0; k < this.filter.length; k++) {
          const j = i0 - this.half + k
          const v = this.buf[j] + frac * (this.buf[j + 1] - this.buf[j])
          sample += v * this.filter[k]
        }
      } else {
        sample = this.buf[i0] + frac * (this.buf[i0 + 1] - this.buf[i0])
      }

      this.out[this.outLength++] = Math.round(Math.max(-1, Math.min(1, sample)) * 32767)
      this.pos += this.ratio

      if (this.outLength === this.frameSamples) {
        const frame = this.out.slice()
        this.port.postMessage(frame.buffer, [frame.buffer])
        this.outLength = 0
      }
    }

    // Drop the history the filter can no longer reach.
    const consumed = Math.floor(this.pos) - this.half
    if (consumed > 0) {
      this.buf = this.buf.slice(Math.min(consumed, this.buf.length))
      this.pos -= consumed
    }

    return true
  }
}

registerProcessor("pcm-capture", PCMCapture)
