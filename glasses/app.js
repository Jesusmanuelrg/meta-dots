import { APP_AUDIO, TALK } from "./protocol.js";
import { createBots, SWIPES } from "./bots.js";

const NOTICE_VISIBLE_MS = 3000;
const CHECK_EVERY_MS = 2000;
const IDLE_PING_MS = 15_000;
const SILENCE_LIMIT_MS = 6000;
const AUDIO_REST_MS = 5000;
const LATE_S = 0.25;
const QUIET = 0.01;
const RETRY_MIN_MS = 500;
const RETRY_MAX_MS = 8000;

// The glasses deliver Neural Band swipes as arrow keys and a pinch as Enter.
const PINCH_KEY = "Enter";
const DOUBLE_PINCH_MS = 400;
const TAP_MS = 300;

const line = document.getElementById("line");

const pinned = { link: null, permission: null, app: null };
let notice = null;
let noticeTimer = 0;
function renderLine() {
  const standing = pinned.link ?? pinned.permission ?? pinned.app;
  const shown = standing ?? notice;
  line.hidden = !shown;
  line.textContent = shown ?? "";
  line.classList.toggle("error", !pinned.link);
}
function pin(what, text) {
  pinned[what] = text;
  renderLine();
}
function showNotice(text) {
  notice = text;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => {
    notice = null;
    renderLine();
  }, NOTICE_VISIBLE_MS);
  renderLine();
}

let audio = null; // made inside a pinch: a browser lets a page make sound only after a gesture
let meter = null;
let playAt = 0;
const playing = new Set();
function wakeAudio() {
  if (typeof AudioContext === "undefined") return;
  if (!audio) {
    audio = new AudioContext({ latencyHint: "interactive" });
    meter = audio.createAnalyser();
    meter.fftSize = 512;
    meter.connect(audio.destination);
  }
  audio.resume();
  restAudioSoon();
}

// A running audio clock keeps the device busy even in silence.
let restTimer = 0;
function restAudioSoon() {
  clearTimeout(restTimer);
  restTimer = setTimeout(() => !playing.size && audio.suspend(), AUDIO_REST_MS);
}

function playAudio(data) {
  const pcm = new Int16Array(data, 0, data.byteLength >> 1);
  if (!audio || !pcm.length) return;
  const buffer = audio.createBuffer(1, pcm.length, APP_AUDIO.sampleRate);
  const channel = buffer.getChannelData(0);
  let peak = 0;
  for (let i = 0; i < pcm.length; i++) {
    channel[i] = pcm[i] / 32768;
    peak = Math.max(peak, Math.abs(channel[i]));
  }
  if (playAt - audio.currentTime > LATE_S && peak < QUIET) return;
  audio.resume();
  const source = audio.createBufferSource();
  source.buffer = buffer;
  source.connect(meter);
  playAt = Math.max(playAt, audio.currentTime + APP_AUDIO.leadMs / 1000);
  source.start(playAt);
  playAt += buffer.duration;
  playing.add(source);
  source.onended = () => {
    playing.delete(source);
    restAudioSoon();
  };
  listenFrame ||= requestAnimationFrame(listen);
}

function dropAudio() {
  for (const source of playing) source.stop();
  playing.clear();
  playAt = 0;
}

let loudness = 0;
let listenFrame = 0;
const samples = new Float32Array(512);
function listen() {
  meter.getFloatTimeDomainData(samples);
  let sum = 0;
  for (const sample of samples) sum += sample * sample;
  const level = Math.min(1, Math.sqrt(sum / samples.length) * 5);
  loudness += (level - loudness) * (level > loudness ? 0.5 : 0.12);
  const quiet = !playing.size && loudness < 0.01;
  if (quiet) loudness = 0;
  listenFrame = quiet ? 0 : requestAnimationFrame(listen);
}

let ws = null;
let retryMs = RETRY_MIN_MS;
let lastPingAt = 0;
let unansweredSince = 0;
function connect() {
  const socket = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws${location.search}`);
  socket.binaryType = "arraybuffer";
  ws = socket;
  socket.onopen = () => {
    retryMs = RETRY_MIN_MS;
    unansweredSince = 0;
    send({ t: "hello" });
    pin("link", null);
  };
  socket.onmessage = (event) => {
    unansweredSince = 0;
    if (typeof event.data !== "string") return playAudio(event.data);
    const msg = JSON.parse(event.data);
    if (msg.t === "status") pin("permission", msg.needs && `Grant ${msg.needs} on the Mac`);
    else if (msg.t === "notice") showNotice(msg.text);
    else if (msg.t === "talk") msg.on ? bots.onTalk(true) : talkEnded();
    else if (msg.t === "bots") bots.onBots(msg);
    else if (msg.t === "looks") bots.onLooks(msg);
    else if (msg.t === "chat") bots.onChat(msg);
  };
  socket.onclose = () => {
    ws = null;
    unanswered = 0;
    stopRecording();
    bots.onTalk(false);
    dropAudio();
    pin("link", "Reconnecting");
    setTimeout(connect, retryMs);
    retryMs = Math.min(retryMs * 2, RETRY_MAX_MS);
  };
}

function send(msg) {
  if (ws?.readyState === WebSocket.OPEN) ws.send(JSON.stringify(msg));
}

function checkLink(pingAfterMs) {
  if (ws?.readyState !== WebSocket.OPEN) return;
  const now = performance.now();
  if (unansweredSince && now - unansweredSince > SILENCE_LIMIT_MS) return ws.close();
  if (unansweredSince || now - lastPingAt < pingAfterMs) return;
  lastPingAt = unansweredSince = now;
  send({ t: "ping" });
}
setInterval(() => checkLink(recording ? 0 : IDLE_PING_MS), CHECK_EVERY_MS);

let recording = null;
let unanswered = 0;
async function startRecording(kind, picture) {
  if (recording) return;
  const mine = (recording = { recorder: null });
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true },
    });
  } catch {
    if (recording !== mine) return;
    recording = null;
    bots.onTalk(false);
    return showNotice("Allow the microphone to talk");
  }
  if (recording !== mine) return stream.getTracks().forEach((track) => track.stop());
  const recorder = new MediaRecorder(stream, { mimeType: TALK.mimeType, audioBitsPerSecond: TALK.bitsPerSecond });
  const socket = ws;
  let sent = Promise.resolve();
  recorder.ondataavailable = (event) => {
    sent = sent.then(async () => {
      const chunk = await event.data.arrayBuffer();
      if (chunk.byteLength && socket?.readyState === WebSocket.OPEN) socket.send(chunk);
    });
  };
  recorder.onstop = () => {
    stream.getTracks().forEach((track) => track.stop());
    sent.then(() => socket?.readyState === WebSocket.OPEN && socket.send(JSON.stringify({ t: "talk", on: false })));
  };
  mine.recorder = recorder;
  send({ t: "talk", on: true, as: kind, picture });
  unanswered++;
  recorder.start(TALK.chunkMs);
}

function stopRecording() {
  const was = recording;
  recording = null;
  if (was?.recorder && was.recorder.state !== "inactive") was.recorder.stop();
}

function talkEnded() {
  unanswered--;
  if (unanswered > 0 || (recording && !recording.recorder)) return;
  stopRecording();
  bots.onTalk(false);
}

const bots = createBots({
  send,
  startTalk: startRecording,
  stopTalk: stopRecording,
  notice: showNotice,
  problem: (text) => pin("app", text),
  voice: () => loudness,
});

let lastPinchAt = -Infinity;
function onPinch() {
  const t = performance.now();
  const second = t - lastPinchAt < DOUBLE_PINCH_MS;
  lastPinchAt = second ? -Infinity : t;
  checkLink(CHECK_EVERY_MS);
  if (!second) bots.pinch();
}

// The band sends a pinch twice: as Enter and as a pointer press. The pointer tells a pinch from a drag, so once
// one has been seen Enter is ignored. Until then Enter waits a moment for it, which covers input without a pointer.
let pointerSeen = false;
const POINTER_WAIT_MS = 100;

let press = null;
addEventListener("pointerdown", () => {
  pointerSeen = true;
  press = { at: performance.now(), moved: false, x: null, y: null };
});
addEventListener("pointermove", (event) => {
  if (!press) return;
  // The press itself is always reported at the display's centre, so movement shows only between moves.
  if (press.x !== null && (event.clientX !== press.x || event.clientY !== press.y)) press.moved = true;
  press.x = event.clientX;
  press.y = event.clientY;
});
addEventListener("pointerup", () => {
  const was = press;
  press = null;
  if (!was || was.moved || performance.now() - was.at >= TAP_MS) return;
  wakeAudio();
  onPinch();
});
addEventListener("pointercancel", () => (press = null));

addEventListener("keydown", (event) => {
  const pinch = event.key === PINCH_KEY;
  if (!pinch && !SWIPES[event.key]) return;
  event.preventDefault();
  if (event.repeat) return;
  if (!pinch) return bots.swipe(event.key);
  wakeAudio();
  setTimeout(() => pointerSeen || onPinch(), POINTER_WAIT_MS);
});

connect();
