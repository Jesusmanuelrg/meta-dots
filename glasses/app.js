// The page on the glasses: the connection to the bridge, the microphone, the app's sound and the Neural Band.
// What is on the display is in bots.js. The bridge serves shared/protocol.ts as /protocol.js, with the types stripped.
import { APP_AUDIO, TALK } from "./protocol.js";
import { createBots, SWIPES } from "./bots.js";

const NOTICE_VISIBLE_MS = 3000;
// How often the link is checked: closely during a talk, and rarely otherwise, so that the radio can rest.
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
// The second pinch of a pair closer than this is dropped: the first one has already acted.
const DOUBLE_PINCH_MS = 400;
// The band also reports a pinch as a pointer press. Released within TAP_MS without moving, it is a pinch.
const TAP_MS = 300;

const line = document.getElementById("line");

// The top line shows one thing. What stands in the way for longer wins over a timed notice.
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

// The app's sound arrives as PCM chunks. Each is put on the audio clock right after the one before, so they play
// without gaps.
let audio = null; // made inside a pinch: a browser lets a page make sound only after a gesture
let meter = null; // hears what is played, for the character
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
  // After the link stalled the sound runs late. The quiet between words is left out until it has caught up.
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

// How loud the bot is right now, 0 to 1. Followed only while something plays.
let loudness = 0;
let listenFrame = 0;
const samples = new Float32Array(512);
function listen() {
  meter.getFloatTimeDomainData(samples);
  let sum = 0;
  for (const sample of samples) sum += sample * sample;
  // Speech at full voice has an RMS near 0.2. Rises fast and falls slowly, like a level meter.
  const level = Math.min(1, Math.sqrt(sum / samples.length) * 5);
  loudness += (level - loudness) * (level > loudness ? 0.5 : 0.12);
  const quiet = !playing.size && loudness < 0.01;
  if (quiet) loudness = 0;
  listenFrame = quiet ? 0 : requestAnimationFrame(listen);
}

let ws = null;
let retryMs = RETRY_MIN_MS;
let lastPingAt = 0;
let unansweredSince = 0; // when the first ping without any message after it left, or 0
function connect() {
  // The access key rides along from the page address.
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
  // A link that went quiet without closing: drop it and reconnect.
  if (unansweredSince && now - unansweredSince > SILENCE_LIMIT_MS) return ws.close();
  if (unansweredSince || now - lastPingAt < pingAfterMs) return;
  lastPingAt = unansweredSince = now;
  send({ t: "ping" });
}
setInterval(() => checkLink(recording ? 0 : IDLE_PING_MS), CHECK_EVERY_MS);

// A talk: the microphone is recorded as one WebM/Opus stream and sent in chunks while it lasts.
let recording = null; // { recorder }, with recorder null while the microphone opens
let unanswered = 0; // talks the bridge was told of and has not called over yet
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
  // The talk was cancelled while the microphone was opening.
  if (recording !== mine) return stream.getTracks().forEach((track) => track.stop());
  const recorder = new MediaRecorder(stream, { mimeType: TALK.mimeType, audioBitsPerSecond: TALK.bitsPerSecond });
  const socket = ws;
  // Chunks are read one after another, so they leave in the order they were recorded.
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

// The bridge calls every talk over once, whoever ended it. Only the last word is about the one going on now.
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
  // The first pinch of a quick pair has already acted, and may have started a call.
  if (!second) bots.pinch();
}

// The band sends a pinch twice: as Enter and as a pointer press. The pointer tells a pinch from a drag, so once
// one has been seen Enter is ignored. Until then Enter waits a moment for it, which covers input without a pointer.
let pointerSeen = false;
const POINTER_WAIT_MS = 100;

let press = null; // { at, moved, x, y }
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
