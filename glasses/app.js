import { createBots, SWIPES } from "./bots.js";
import { createMic } from "./mic.js";
import { createSound } from "./sound.js";

const NOTICE_VISIBLE_MS = 3000;
const CHECK_EVERY_MS = 2000;
const IDLE_PING_MS = 15_000;
const SILENCE_LIMIT_MS = 6000;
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

const sound = createSound();
const mic = createMic({ link: () => (ws?.readyState === WebSocket.OPEN ? ws : null), onEnd: () => bots.onTalk(false), notice: showNotice });
const bots = createBots({ send, mic, notice: showNotice, problem: (text) => pin("app", text), voice: sound.loudness });

let ws = null;
let retryMs = RETRY_MIN_MS;
let lastPingAt = 0;
let unansweredPingAt = 0;
function connect() {
  const socket = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws${location.search}`);
  socket.binaryType = "arraybuffer";
  ws = socket;
  socket.onopen = () => {
    retryMs = RETRY_MIN_MS;
    unansweredPingAt = 0;
    send({ t: "hello" });
    pin("link", null);
  };
  socket.onmessage = (event) => {
    unansweredPingAt = 0;
    if (typeof event.data !== "string") return sound.play(event.data);
    const msg = JSON.parse(event.data);
    if (msg.t === "status") pin("permission", msg.needs && `Grant ${msg.needs} on the Mac`);
    else if (msg.t === "notice") showNotice(msg.text);
    else if (msg.t === "talk") msg.on ? bots.onTalk(true) : mic.ended(msg.id);
    else if (msg.t === "bots") bots.onBots(msg);
    else if (msg.t === "looks") bots.onLooks(msg);
    else if (msg.t === "chat") bots.onChat(msg);
  };
  socket.onclose = () => {
    ws = null;
    mic.stop();
    bots.onTalk(false);
    sound.drop();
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
  if (unansweredPingAt && now - unansweredPingAt > SILENCE_LIMIT_MS) return ws.close();
  if (unansweredPingAt || now - lastPingAt < pingAfterMs) return;
  lastPingAt = unansweredPingAt = now;
  send({ t: "ping" });
}
setInterval(() => checkLink(mic.isOn() ? 0 : IDLE_PING_MS), CHECK_EVERY_MS);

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
  sound.wake();
  onPinch();
});
addEventListener("pointercancel", () => (press = null));

addEventListener("keydown", (event) => {
  const pinch = event.key === PINCH_KEY;
  if (!pinch && !SWIPES[event.key]) return;
  event.preventDefault();
  if (event.repeat) return;
  if (!pinch) return bots.swipe(event.key);
  sound.wake();
  setTimeout(() => pointerSeen || onPinch(), POINTER_WAIT_MS);
});

connect();
