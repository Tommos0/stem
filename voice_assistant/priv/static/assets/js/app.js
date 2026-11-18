// Voice assistant frontend: record a turn, send it to the server, play the reply.
// The server does STT -> LLM -> TTS; this file only captures and plays audio.

const statusEl = document.getElementById("status");
const talkButton = document.getElementById("talk");
const conversationEl = document.getElementById("conversation");

const MIME_CANDIDATES = ["audio/webm;codecs=opus", "audio/webm", "audio/mp4"];
const SILENCE_MS = 1400;
const MIN_SPEECH_MS = 700;
const RMS_THRESHOLD = 0.015;

let recorder = null;
let chunks = [];
let mimeType = "";
let stream = null;
let audioContext = null;
let analyser = null;
let silenceSince = null;
let startedAt = 0;
let vadTimer = null;
let history = [];

function setStatus(text, state) {
  statusEl.textContent = text;
  statusEl.classList.toggle("is-error", state === "error");
  statusEl.classList.toggle("is-active", state === "active");
}

function setRecording(recording) {
  talkButton.classList.toggle("is-recording", recording);
  talkButton.setAttribute("aria-pressed", String(recording));
}

function pickMimeType() {
  if (!window.MediaRecorder) return null;
  return MIME_CANDIDATES.find((type) => MediaRecorder.isTypeSupported(type)) || "";
}

async function startRecording() {
  if (recorder) return;

  setStatus("Listening…", "active");

  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
      },
    });
  } catch (error) {
    setStatus("Microphone access was blocked — allow it in the browser and try again.", "error");
    return;
  }

  mimeType = pickMimeType();

  if (mimeType === null) {
    setStatus("This browser cannot record audio. Try Chrome, Edge or Firefox.", "error");
    stopStream();
    return;
  }

  startVad();

  chunks = [];
  recorder = new MediaRecorder(stream, mimeType ? { mimeType } : undefined);
  recorder.ondataavailable = (event) => {
    if (event.data && event.data.size > 0) chunks.push(event.data);
  };
  recorder.onstop = () => {
    const blob = new Blob(chunks, { type: mimeType || "audio/webm" });
    sendTurn(blob);
  };

  recorder.start(100);
  startedAt = Date.now();
  setRecording(true);
}

function stopRecording() {
  if (!recorder || recorder.state === "inactive") return;
  recorder.stop();
  recorder = null;
  stopVad();
  stopStream();
  setRecording(false);
}

function stopStream() {
  if (stream) {
    stream.getTracks().forEach((track) => track.stop());
    stream = null;
  }

  if (audioContext) {
    audioContext.close().catch(() => {});
    audioContext = null;
    analyser = null;
  }
}

// Simple voice-activity detection: stop automatically once the user has been
// silent for SILENCE_MS after having spoken for at least MIN_SPEECH_MS.
function startVad() {
  audioContext = new (window.AudioContext || window.webkitAudioContext)();
  const source = audioContext.createMediaStreamSource(stream);
  analyser = audioContext.createAnalyser();
  analyser.fftSize = 1024;
  source.connect(analyser);

  const samples = new Uint8Array(analyser.fftSize);
  silenceSince = null;

  vadTimer = setInterval(() => {
    if (!analyser || !recorder) return;

    analyser.getByteTimeDomainData(samples);

    let sum = 0;
    for (let i = 0; i < samples.length; i += 1) {
      const value = (samples[i] - 128) / 128;
      sum += value * value;
    }

    const rms = Math.sqrt(sum / samples.length);
    const elapsed = Date.now() - startedAt;

    if (rms > RMS_THRESHOLD) {
      silenceSince = null;
    } else if (silenceSince === null) {
      silenceSince = Date.now();
    }

    if (
      elapsed > MIN_SPEECH_MS &&
      silenceSince !== null &&
      Date.now() - silenceSince > SILENCE_MS
    ) {
      stopRecording();
    }
  }, 100);
}

function stopVad() {
  if (vadTimer) {
    clearInterval(vadTimer);
    vadTimer = null;
  }
}

function addTurn(role, text) {
  if (!text) return;

  const turn = document.createElement("div");
  turn.className = `va-turn ${role === "user" ? "is-you" : "is-assistant"}`;

  const label = document.createElement("div");
  label.className = "va-role";
  label.textContent = role === "user" ? "You" : "Assistant";

  const bubble = document.createElement("div");
  bubble.className = "va-bubble";
  bubble.textContent = text;

  turn.append(label, bubble);
  conversationEl.append(turn);
  turn.scrollIntoView({ behavior: "smooth", block: "end" });
}

async function sendTurn(blob) {
  if (!blob || blob.size === 0) {
    setStatus("Nothing was recorded — click the mic and speak.", "error");
    return;
  }

  setStatus("Transcribing…", "active");

  const form = new FormData();
  form.append("audio", blob, mimeType && mimeType.includes("mp4") ? "audio.mp4" : "audio.webm");
  form.append("history", JSON.stringify(history));

  let response;

  try {
    response = await fetch("/api/round", { method: "POST", body: form });
  } catch (error) {
    setStatus("Could not reach the server — is it running?", "error");
    return;
  }

  if (!response.ok) {
    let message = "The assistant could not answer.";

    try {
      const body = await response.json();
      if (body.error) message = body.error;
    } catch (error) {
      // keep the generic message
    }

    setStatus(message, "error");
    return;
  }

  const transcript = decodeHeader(response.headers.get("x-transcript"));
  const reply = decodeHeader(response.headers.get("x-reply"));

  addTurn("user", transcript);
  addTurn("assistant", reply);

  if (transcript) {
    history.push({ role: "user", content: transcript });
    history.push({ role: "assistant", content: reply });
    if (history.length > 20) history = history.slice(-20);
  }

  setStatus("Speaking…", "active");
  playReply(await response.blob());
}

function decodeHeader(value) {
  if (!value) return "";
  try {
    return decodeURIComponent(value);
  } catch (error) {
    return value;
  }
}

function playReply(audioBlob) {
  const url = URL.createObjectURL(audioBlob);
  const player = new Audio(url);

  const finish = () => {
    URL.revokeObjectURL(url);
    setStatus("Click the mic to talk.");
  };

  player.onended = finish;
  player.onerror = finish;

  player.play().catch(() => {
    URL.revokeObjectURL(url);
    setStatus("Click the mic to talk (the browser blocked autoplay).");
  });
}

talkButton.addEventListener("click", () => {
  if (recorder) {
    stopRecording();
  } else {
    startRecording();
  }
});
