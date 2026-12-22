import { createBlob } from "./blob.js";
import { createCamera } from "./camera.js";

export const SWIPES = { ArrowLeft: ["side", -1], ArrowRight: ["side", 1], ArrowUp: ["up"], ArrowDown: ["down"] };
const SCROLL_BY = 0.6;
const FACE_SCALE = { browse: 0.82, menu: 0.7, call: 0.88, listen: 0.42, read: 0.24 };
const GLIDE_MS = 400;
const FRAME_MS = 12;
const STATUS = { sending: "Sending", waiting: "Thinking" };
const UNSENT = ["opening", "listening", "sending"];

export function createBots({ send, startTalk, stopTalk, notice, problem, voice }) {
  const $ = (id) => document.getElementById(id);
  const body = document.body;
  const blob = createBlob($("bot-face"));
  const camera = createCamera($("bot-camera"));
  const looks = new Map();
  let bots = null;
  let chat = null;
  let at = 0;
  let inView = null;
  let view = "browse";
  let option = "call";
  let cameraFrom = "menu";

  const name = () => bots?.names[at];

  function show(next) {
    view = next;
    body.dataset.bots = next;
    render();
  }

  function render() {
    $("bots").hidden = name() === undefined;
    $("bot-name").textContent = name() ?? "";
    for (const pill of $("bot-menu").children) {
      pill.classList.toggle("picked", pill.dataset.do === option);
      pill.hidden = pill.dataset.do === "show" && !bots?.canShow;
    }
    $("bot-status").textContent =
      view === "call" ? (chat?.state === "sending" ? "Showing" : bots?.calling ? "On a call" : "Calling")
      : view === "listen" ? (chat?.state === "listening" ? "Listening" : "Getting ready")
      : view === "read" ? (STATUS[chat?.state] ?? "")
      : view === "browse" && bots?.working[at] ? "Working"
      : "";
    $("bot-heard").textContent = view === "listen" || view === "read" ? (chat?.heard ?? "") : view === "call" ? (chat?.reply ?? "") : "";
    $("bot-reply").textContent = view === "read" ? (chat?.reply ?? "") : "";
    if (view === "list") renderList();
    if (view === "thread") renderThread();
    drawFace();
  }

  function renderList() {
    const list = $("bot-list");
    list.replaceChildren(
      ...bots.names.map((bot, index) => {
        const row = document.createElement("li");
        const dot = document.createElement("i");
        dot.style.background = looks.get(bot)?.color ?? "#888";
        row.append(dot, bot);
        row.classList.toggle("at", index === at);
        return row;
      }),
    );
    list.children[at]?.scrollIntoView({ block: "center" });
  }

  function renderThread() {
    const thread = $("bot-thread");
    const lines = chat?.thread ?? [];
    const drawn = JSON.stringify(lines);
    if (thread.dataset.lines === drawn) return;
    thread.dataset.lines = drawn;
    thread.replaceChildren(
      ...lines.map((line) => {
        const bubble = document.createElement("p");
        bubble.className = line.from;
        bubble.textContent = line.text;
        return bubble;
      }),
    );
    thread.scrollTop = thread.scrollHeight;
  }

  function go(to, from) {
    if (!bots?.names.length) return;
    at = (to + bots.names.length) % bots.names.length;
    inView = name();
    send({ t: "pick", bot: inView });
    body.style.setProperty("--swap", from);
    body.classList.add("swap-jump");
    void body.offsetWidth;
    blob?.show(looks.get(name()));
    body.classList.remove("swap-jump");
    render();
  }

  function dictate(picture) {
    if (UNSENT.includes(chat?.state)) return;
    chat = null;
    $("bot-reply").scrollTop = 0;
    startTalk("message", picture);
    show("listen");
  }

  async function openCamera() {
    cameraFrom = view;
    show("camera");
    try {
      await camera.open();
    } catch (error) {
      if (view !== "camera") return;
      closeCamera();
      notice(error.name === "NotAllowedError" ? "Allow the camera to show what you see" : "The camera is not available here");
    }
  }

  function closeCamera() {
    camera.close();
    show(cameraFrom);
  }

  const scroll = (id, by) => $(id).scrollBy({ top: by * $(id).clientHeight * SCROLL_BY, behavior: "smooth" });

  const views = {
    browse: {
      side: (by) => go(at + by, by),
      down: () => name() !== undefined && show("list"),
      pinch() {
        if (name() === undefined) return;
        if (bots.canCall) return show("menu");
        if (body.classList.contains("talking")) stopTalk();
        else startTalk("call");
      },
    },
    list: {
      side: (by) => by < 0 && show("browse"),
      up: () => go(at - 1, 0),
      down: () => go(at + 1, 0),
      pinch: () => show(bots.canCall ? "menu" : "browse"),
    },
    menu: {
      side(by) {
        const options = [...$("bot-menu").children].filter((pill) => !pill.hidden).map((pill) => pill.dataset.do);
        option = options[(options.indexOf(option) + by + options.length) % options.length];
        render();
      },
      down: () => show("browse"),
      pinch() {
        if (option === "message") return dictate();
        if (option === "show") return openCamera();
        chat = null;
        startTalk("call");
        show("call");
      },
    },
    call: {
      up: () => bots.canShow && bots.calling && openCamera(),
      down: () => views.call.pinch(),
      pinch() {
        stopTalk();
        show("menu");
      },
    },
    camera: {
      down: closeCamera,
      pinch() {
        const picture = camera.take();
        if (!picture) return;
        if (cameraFrom === "menu") return dictate(picture);
        send({ t: "show", picture });
        show("call");
      },
    },
    listen: {
      down() {
        send({ t: "cancel" });
        stopTalk();
        show("menu");
      },
      pinch() {
        stopTalk();
        show("read");
      },
    },
    read: {
      side(by) {
        if (by > 0) return show("thread");
        send({ t: "cancel" });
        show("menu");
      },
      up: () => scroll("bot-reply", -1),
      down: () => scroll("bot-reply", 1),
      pinch: () => dictate(),
    },
    thread: {
      side: (by) => by < 0 && show("read"),
      up: () => scroll("bot-thread", -1),
      down: () => scroll("bot-thread", 1),
      pinch: () => dictate(),
    },
  };

  function mood() {
    if (view === "listen") return "listening";
    if (view === "call") return voice() > 0.02 ? "speaking" : "listening";
    if ((view === "read" || view === "thread") && STATUS[chat?.state]) return "thinking";
    return bots?.working[at] ? "thinking" : "idle";
  }

  let side = 0;
  let sideAt = 0;
  function sideNow(ms) {
    const wanted = Math.round($("bot-face").clientWidth * Math.min(devicePixelRatio, 2) * FACE_SCALE[view]);
    if (wanted >= side) sideAt = ms;
    if (wanted >= side || ms - sideAt > GLIDE_MS) side = wanted;
    return side;
  }

  let pending = false;
  const faceShows = () => blob && name() !== undefined && !document.hidden && view in FACE_SCALE;
  function drawFace() {
    if (pending || !faceShows()) return;
    pending = true;
    requestAnimationFrame((ms) => {
      const stays = faceShows() ? blob.draw(ms / 1000, mood(), voice(), sideNow(ms)) : 0;
      setTimeout(() => {
        pending = false;
        drawFace();
      }, Math.max(stays - FRAME_MS, 0));
    });
  }

  document.addEventListener("visibilitychange", () => {
    if (document.hidden && view === "camera") closeCamera();
    drawFace();
  });

  return {
    onBots(msg) {
      const first = bots === null;
      const known = msg.names.indexOf(inView);
      if (known >= 0 && known !== msg.picked && !bots.names.length) send({ t: "pick", bot: inView });
      bots = msg;
      at = Math.max(known >= 0 ? known : msg.picked, 0);
      inView = name() ?? inView;
      if (first) show("browse");
      blob?.show(looks.get(name()));
      render();
      problem(!blob ? "This browser cannot draw the bots" : !msg.app ? "Open the app on the Mac" : !msg.names.length ? `No bot in view in ${msg.app}. Open its page` : null);
    },

    onLooks(msg) {
      for (const look of msg.looks) looks.set(look.name, look);
      blob?.show(looks.get(name()));
      render();
    },

    onChat(msg) {
      chat = msg;
      if (msg.state === "failed" && (view === "listen" || (view === "call" && !bots?.calling))) {
        stopTalk();
        show("read");
      }
      render();
    },

    onTalk(on) {
      body.classList.toggle("talking", on);
      if (on) return;
      if (view === "camera" && cameraFrom === "call") camera.close();
      if (view === "call" || view === "listen" || (view === "camera" && cameraFrom === "call")) show("menu");
    },

    swipe(key) {
      if (!bots) return;
      const [gesture, argument] = SWIPES[key];
      views[view][gesture]?.(argument);
    },

    pinch() {
      if (bots) views[view].pinch();
    },
  };
}
