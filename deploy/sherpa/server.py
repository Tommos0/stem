#!/usr/bin/env python3
"""The local speech service (specs/sherpa.md, SHERPA-1, SHERPA-2).

One process answers four endpoints on 127.0.0.1:5001, all of them offline and
none of them needing a key:

    GET    /info                  what it has loaded
    POST   /tts                   a clause of text -> a WAV
    POST   /asr?model=NAME        PCM16 16 kHz mono -> {"text": ...}
    POST   /vad?session=ID        PCM16 16 kHz mono -> {"scores": [...]}
    DELETE /vad?session=ID        drop that session's model state

Speech to text and synthesis are sherpa-onnx: parakeet for recognition, piper
voices for synthesis. Voice activity is silero, run here rather than through
sherpa-onnx's own detector, because the app's detector states the policy and
wants a score per window (SHERPA-9, SHERPA-10); this service only supplies the
score.

The app starts and supervises none of this: it is a program on the machine,
installed and run by its own unit (SHERPA-1, specs/deploy.md, DEPLOY-14 to
DEPLOY-18).

    python3 server.py --model-dir ~/.local/share/sherpa/models \
                      --voice-dir ~/.local/share/sherpa/voices
"""

import argparse
import io
import json
import os
import re
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
import onnxruntime as ort
import sherpa_onnx

# What the app's transport delivers and what every model here is given
# (specs/transport.md, XPORT-3).
SAMPLE_RATE = 16000

# What silero scores at once: 512 samples, 32 ms (SHERPA-9, SHERPA-12).
WINDOW_SAMPLES = 512

# A call's detector state is dropped when its session ends; a session that never
# says so is dropped after this long, so a crashed call cannot leave one behind
# (SHERPA-11).
SESSION_IDLE_SECONDS = 300

# How many threads one model may use. Two is measured rather than assumed: on
# this four-core machine three threads decoded 3 s of audio in about 1550 ms and
# four in about 2100 ms where two decoded it in 700 ms onnxruntime's pool
# spending its cores on itself. The machine also runs the app, and a service
# that takes every core slows the very path it serves.
NUM_THREADS = 2

DEFAULT_MODEL_DIR = os.environ.get("SHERPA_MODEL_DIR", os.path.expanduser("~/.local/share/sherpa/models"))
DEFAULT_VOICE_DIR = os.environ.get("SHERPA_VOICE_DIR", os.path.expanduser("~/.local/share/sherpa/voices"))
DEFAULT_ASR_MODEL = os.environ.get("SHERPA_ASR_MODEL", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8")
DEFAULT_VAD_MODEL = os.environ.get("SHERPA_VAD_MODEL", "silero_vad.onnx")


def pcm16_to_float(samples: bytes) -> np.ndarray:
    """The transport's own format, read as the [-1, 1] every model here wants."""
    return np.frombuffer(samples, dtype="<i2").astype(np.float32) / 32768.0


def float_to_wav(samples: np.ndarray, sample_rate: int) -> bytes:
    """One clause's audio as a WAV at the voice's own rate.

    The rate is the voice's and not the transport's: the app reads it out of
    this header and brings the audio to 16 kHz itself (SHERPA-3, PIPER-4).
    """
    samples = np.asarray(samples, dtype=np.float32)
    pcm = np.clip(samples * 32768.0, -32768.0, 32767.0).astype("<i2").tobytes()
    buffer = io.BytesIO()

    with wave.open(buffer, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(sample_rate)
        wav.writeframes(pcm)

    return buffer.getvalue()


class Recognizers:
    """The parakeet transducers this installation has, loaded on first use.

    Loading a recogniser reads hundreds of megabytes, so it happens when a model
    is first asked for rather than at start: a service whose speech-to-text is
    never used is a service that never pays for it.
    """

    def __init__(self, model_dir: str):
        self.model_dir = model_dir
        # One decode at a time (SHERPA-17): a copy of this service that let a
        # hypothesis and a final decode together delivered the final in 2215 ms
        # where the serialised one delivered it in 1684 ms, the second decode
        # spending the cores the first one needs.
        self.lock = threading.Lock()
        # How many finals are waiting or being decoded, so a hypothesis can stand
        # aside for one (SHERPA-17).
        self.finals = 0
        self.state_lock = threading.Lock()
        # Loading a model is its own lock: a lookup must not wait behind a
        # decode, or a hypothesis would queue for the recogniser it is told to
        # stand aside for (SHERPA-17).
        self.load_lock = threading.Lock()
        self.models: dict[str, sherpa_onnx.OfflineRecognizer] = {}

    def has(self, name: str) -> bool:
        return os.path.isdir(os.path.join(self.model_dir, name))

    def names(self) -> list[str]:
        if not os.path.isdir(self.model_dir):
            return []

        return sorted(
            name
            for name in os.listdir(self.model_dir)
            if self.has(name) and find_model_file(self.model_dir, name, "encoder")
        )

    def get(self, name: str) -> sherpa_onnx.OfflineRecognizer:
        recognizer = self.models.get(name)

        if recognizer is not None:
            return recognizer

        with self.load_lock:
            if name not in self.models:
                self.models[name] = self.load(name)

            return self.models[name]

    def load(self, name: str) -> sherpa_onnx.OfflineRecognizer:
        directory = os.path.join(self.model_dir, name)
        tokens = os.path.join(directory, "tokens.txt")

        if not os.path.isfile(tokens):
            raise FileNotFoundError(f"{name} has no tokens.txt")

        return sherpa_onnx.OfflineRecognizer.from_transducer(
            encoder=find_model_file(self.model_dir, name, "encoder"),
            decoder=find_model_file(self.model_dir, name, "decoder"),
            joiner=find_model_file(self.model_dir, name, "joiner"),
            tokens=tokens,
            num_threads=NUM_THREADS,
            sample_rate=SAMPLE_RATE,
            feature_dim=80,
            decoding_method="greedy_search",
            model_type="nemo_transducer",
        )

    def transcribe(self, name: str, samples: bytes, partial: bool = False) -> str:
        """One buffer's transcript, a hypothesis standing aside (SHERPA-17).

        A final is what a call waits for, so it always decodes. A hypothesis —
        the rolling one the live transcript is drawn from — is answered with an
        empty transcript when the recogniser is already decoding or a final is
        waiting, rather than queueing behind it. A decode cannot be interrupted
        once it has started, so the one a final can still wait for is the one
        already running, and the app's three second pace is what keeps that one
        short and rare (SHERPA-7).
        """
        recognizer = self.get(name)

        if partial:
            if not self.lock.acquire(blocking=False):
                return ""

            try:
                with self.state_lock:
                    final_waiting = self.finals > 0

                return "" if final_waiting else self.decode(recognizer, samples)
            finally:
                self.lock.release()

        with self.state_lock:
            self.finals += 1

        try:
            with self.lock:
                return self.decode(recognizer, samples)
        finally:
            with self.state_lock:
                self.finals -= 1

    def decode(self, recognizer, samples: bytes) -> str:
        stream = recognizer.create_stream()
        stream.accept_waveform(SAMPLE_RATE, pcm16_to_float(samples))
        recognizer.decode_stream(stream)

        return stream.result.text


_phonemizer = None
_phonemizer_lock = threading.Lock()


def espeak_voice(model: str, name: str) -> str:
    """The espeak voice a model card names, e.g. `nl` for a Dutch voice.

    A card that is missing or unreadable falls back to the language in the
    voice's own name, which is how the releases name them.
    """
    try:
        with open(model + ".json", encoding="utf-8") as card:
            espeak = json.load(card).get("espeak") or {}

        return espeak.get("voice") or name.split("_")[0]
    except (OSError, ValueError):
        return name.split("_")[0]


def phonemizer():
    """The espeak frontend these voices are spoken through (SHERPA-4).

    sherpa-onnx 2.x no longer tokenises a piper voice's text itself — a VITS
    model's `data_dir` is ignored and the text is expected to arrive as phoneme
    codepoints — so the phonemes come from `piper-tts`, whose bundled espeak is
    the one these voices were trained with.
    """
    global _phonemizer

    with _phonemizer_lock:
        if _phonemizer is None:
            from piper.phonemize_espeak import EspeakPhonemizer

            _phonemizer = EspeakPhonemizer()

        return _phonemizer


def phoneme_codepoints(model: str, name: str, text: str) -> list[list[int]]:
    """The text's phonemes, one list of codepoints per sentence."""
    sentences = phonemizer().phonemize(espeak_voice(model, name), text)

    return [[ord(character) for character in sentence] for sentence in sentences]


class Voices:
    """The piper voices this installation has, loaded on first use (SHERPA-4).

    A voice is a directory of its own — what the release archives unpack to,
    named after the archive rather than after the voice — or a bare `.onnx` in
    the voice directory. Either way the voice's name is its model file's, so a
    voice is asked for by the name the app is configured with, and the archive's
    own name is accepted for it too.
    """

    def __init__(self, voice_dir: str):
        self.voice_dir = voice_dir
        self.lock = threading.Lock()
        self.voices: dict[str, sherpa_onnx.OfflineTts] = {}
        self.models: dict[str, str] = {}
        self.aliases: dict[str, str] = {}

    def scan(self) -> None:
        """What is installed, read off the directory. Called on every request, so
        a voice installed while the service runs is one it offers (SHERPA-4)."""
        models: dict[str, str] = {}
        aliases: dict[str, str] = {}

        if os.path.isdir(self.voice_dir):
            for entry in sorted(os.listdir(self.voice_dir)):
                path = os.path.join(self.voice_dir, entry)

                if os.path.isfile(path) and entry.endswith(".onnx"):
                    models[entry[: -len(".onnx")]] = path
                elif os.path.isdir(path):
                    for inner in sorted(os.listdir(path)):
                        if inner.endswith(".onnx"):
                            name = inner[: -len(".onnx")]
                            models[name] = os.path.join(path, inner)
                            aliases[entry] = name

        self.models, self.aliases = models, aliases

    def names(self) -> list[str]:
        self.scan()

        return sorted(self.models)

    def path(self, voice: str) -> str | None:
        self.scan()

        return self.models.get(voice) or self.models.get(self.aliases.get(voice, ""))

    def default(self) -> str | None:
        names = self.names()

        return names[0] if names else None

    def get(self, voice: str | None) -> tuple[sherpa_onnx.OfflineTts, str]:
        name = voice or self.default()

        if name is None:
            raise FileNotFoundError(f"no voice is installed in {self.voice_dir}")

        with self.lock:
            if name not in self.voices:
                self.voices[name] = self.load(name)

            return self.voices[name], name

    def load(self, name: str) -> sherpa_onnx.OfflineTts:
        model = self.path(name)

        if model is None:
            raise FileNotFoundError(f"{name} is not installed in {self.voice_dir}")

        directory = os.path.dirname(model)

        config = sherpa_onnx.OfflineTtsConfig(
            model=sherpa_onnx.OfflineTtsModelConfig(
                vits=sherpa_onnx.OfflineTtsVitsModelConfig(
                    model=model,
                    tokens=os.path.join(directory, "tokens.txt"),
                ),
                num_threads=NUM_THREADS,
                provider="cpu",
            ),
            # One clause is one sentence: the app decides where a clause ends
            # (specs/latency.md, LAT-3), and this service does not add pauses of
            # its own beyond the small one a sentence gets.
            max_num_sentences=1,
            silence_scale=0.2,
        )

        return sherpa_onnx.OfflineTts(config)

    def say(self, text: str, voice: str | None, speed: float | None, speaker: int | None) -> tuple[bytes, str]:
        tts, name = self.get(voice)
        model = self.path(name)

        generation = sherpa_onnx.GenerationConfig()
        generation.phoneme_codepoints = phoneme_codepoints(model, name, text)
        generation.speed = speed if speed else 1.0
        generation.sid = speaker or 0

        with self.lock:
            audio = tts.generate(text, generation)

        return float_to_wav(audio.samples, audio.sample_rate), name


class Silero:
    """Silero, scored a window at a time, with a state per session (SHERPA-9,
    SHERPA-11).

    The model is a stateful one: what it answers about a window depends on the
    audio before it, so each call's detector gets its own state and the state
    goes when the session does. This is why the service holds the state and not
    the app: the app's detector wants a score per window and knows nothing about
    what the model remembers.
    """

    def __init__(self, model_dir: str, name: str):
        path = os.path.join(model_dir, name)
        self.path = path
        self.lock = threading.Lock()
        self.sessions: dict[str, dict] = {}
        self.session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])

    def ready(self) -> bool:
        return os.path.isfile(self.path)

    def scores(self, session: str, samples: bytes) -> list[float]:
        if len(samples) % (WINDOW_SAMPLES * 2) != 0:
            raise ValueError(f"the audio is not a whole number of {WINDOW_SAMPLES}-sample windows")

        windows = pcm16_to_float(samples).reshape(-1, WINDOW_SAMPLES)
        scores = []

        with self.lock:
            state = self.sessions.setdefault(
                session, {"h": np.zeros((2, 1, 64), np.float32), "c": np.zeros((2, 1, 64), np.float32)}
            )
            state["at"] = time.time()

            for window in windows:
                prob, h, c = self.session.run(
                    None, {"x": window.reshape(1, -1), "h": state["h"], "c": state["c"]}
                )
                state["h"], state["c"] = h, c
                scores.append(float(prob[0][0]))

            self.prune()

        return scores

    def drop(self, session: str) -> bool:
        with self.lock:
            return self.sessions.pop(session, None) is not None

    def prune(self) -> None:
        """A session nothing has asked about for a while is a call that is gone
        without saying so (SHERPA-11)."""
        now = time.time()

        for session in [s for s, state in self.sessions.items() if now - state["at"] > SESSION_IDLE_SECONDS]:
            self.sessions.pop(session, None)


def find_model_file(model_dir: str, name: str, part: str) -> str:
    """A model file by the part it plays, so an int8 and an fp32 export are both
    found by the same name."""
    directory = os.path.join(model_dir, name)

    for entry in sorted(os.listdir(directory)):
        if entry.startswith(part) and entry.endswith(".onnx"):
            return os.path.join(directory, entry)

    return ""


class Handler(BaseHTTPRequestHandler):
    server_version = "sherpa-speech"

    # The app's own log is where a call is read (specs/call-log.md); this one
    # says what it was asked, once per request.
    def log_message(self, fmt, *args):
        if self.server.verbose:
            print(f"{self.address_string()} {fmt % args}", flush=True)

    def send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self) -> bytes:
        length = int(self.headers.get("content-length") or 0)

        return self.rfile.read(length) if length else b""

    def query(self) -> dict:
        match = re.search(r"\?(.*)$", self.path)

        if not match:
            return {}

        return {
            key: value
            for key, _, value in (
                part.partition("=") for part in match.group(1).split("&") if part
            )
        }

    def route(self) -> str:
        return re.sub(r"\?.*$", "", self.path).rstrip("/") or "/"

    def do_GET(self):
        if self.route() == "/info":
            self.send_json(
                200,
                {
                    "service": "sherpa-onnx",
                    "sample_rate": SAMPLE_RATE,
                    "asr": {"models": self.server.recognizers.names()},
                    "tts": {"voices": self.server.voices.names()},
                    "vad": {"model": self.server.vad_model, "window_samples": WINDOW_SAMPLES},
                },
            )
        else:
            self.send_json(404, {"error": f"no such endpoint: {self.path}"})

    def do_POST(self):
        try:
            route = self.route()

            if route == "/tts":
                self.say()
            elif route == "/asr":
                self.transcribe()
            elif route == "/vad":
                self.score()
            else:
                self.send_json(404, {"error": f"no such endpoint: {self.path}"})
        except Exception as error:  # noqa: BLE001 - every failure is the caller's answer
            self.send_json(500, {"error": f"{type(error).__name__}: {error}"})

    def do_DELETE(self):
        if self.route() == "/vad":
            session = self.query().get("session", "")

            if not session:
                self.send_json(400, {"error": "no session was named"})
            else:
                self.send_json(200, {"dropped": self.server.silero.drop(session)})
        else:
            self.send_json(404, {"error": f"no such endpoint: {self.path}"})

    def say(self):
        request = json.loads(self.body() or b"{}")
        text = request.get("text") or ""

        if not text:
            self.send_json(400, {"error": "no text was given"})
            return

        audio, voice = self.server.voices.say(
            text, request.get("voice"), request.get("speed"), request.get("speaker")
        )

        self.send_response(200)
        self.send_header("content-type", "audio/wav")
        self.send_header("content-length", str(len(audio)))
        self.send_header("x-voice", voice)
        self.end_headers()
        self.wfile.write(audio)

    def transcribe(self):
        model = self.query().get("model") or self.server.asr_model

        if not self.server.recognizers.has(model):
            self.send_json(404, {"error": f"no such model: {model}"})
            return

        # `partial=1` marks a hypothesis of audio still arriving (SHERPA-17).
        partial = self.query().get("partial") not in (None, "", "0")

        self.send_json(
            200, {"text": self.server.recognizers.transcribe(model, self.body(), partial)}
        )

    def score(self):
        session = self.query().get("session", "")

        if not session:
            self.send_json(400, {"error": "no session was named"})
            return

        self.send_json(200, {"scores": self.server.silero.scores(session, self.body())})


def main() -> int:
    parser = argparse.ArgumentParser(description="the local speech service (specs/sherpa.md)")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5001)
    parser.add_argument("--model-dir", default=DEFAULT_MODEL_DIR)
    parser.add_argument("--voice-dir", default=DEFAULT_VOICE_DIR)
    parser.add_argument("--asr-model", default=DEFAULT_ASR_MODEL)
    parser.add_argument("--vad-model", default=DEFAULT_VAD_MODEL)
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()

    server = ThreadingHTTPServer((args.host, args.port), Handler)
    server.daemon_threads = True
    server.verbose = args.verbose
    server.recognizers = Recognizers(args.model_dir)
    server.voices = Voices(args.voice_dir)
    server.silero = Silero(args.model_dir, args.vad_model)
    server.asr_model = args.asr_model
    server.vad_model = args.vad_model

    print(
        f"listening on {args.host}:{args.port} — "
        f"{len(server.recognizers.names())} recognisers, {len(server.voices.names())} voices, "
        f"silero {'ready' if server.silero.ready() else 'MISSING'}",
        flush=True,
    )

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
