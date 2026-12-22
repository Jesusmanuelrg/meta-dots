import { createBlob } from "./blob.js";
import { createCamera } from "./camera.js";

export const SWIPES = { ArrowLeft: ["side", -1], ArrowRight: ["side", 1], ArrowUp: ["up"], ArrowDown: ["down"] };
const SCROLL_BY = 0.6;
const HIDDEN_FACE = 0.82;
const GLIDE_MS = 400; // a little longer than the glide of --bot-scale in style.css
const FRAME_MS = 12; // a timer set this much early still meets the next screen refresh
const ANSWERING = { sending: "Sending", waiting: "Thinking" };
const UNSENT = ["opening", "listening", "sending"];

export function createBots({ send, mic, notice, problem, voice }) {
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
  let talking = false;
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
    const { face = HIDDEN_FACE, status, heard, reply } = views[view];
    body.style.setProperty("--bot-scale", face);
    $("bot-status").textContent = status?.() ?? "";
    $("bot-heard").textContent = heard?.() ?? "";
    $("bot-reply").textContent = reply?.() ?? "";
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
    if (UNSENT.includes(chat?.state) || !mic.start({ as: "message", picture })) return false;
    chat = null;
    $("bot-reply").scrollTop = 0;
    show("listen");
    return true;
  }

  function call() {
    if (!mic.start({ as: "call" })) return;
    chat = null;
    show("call");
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

  // face: how large the character is. Left out where it does not show, and then nothing is drawn.
  const views = {
    browse: {
      face: 0.82,
      status: () => (talking ? "Talking" : bots?.working[at] ? "Working" : ""),
      side: (by) => go(at + by, by),
      down: () => name() !== undefined && show("list"),
      pinch() {
        if (name() === undefined) return;
        if (bots.canCall) show("menu");
        else if (!bots.handsOff) notice("The bot cannot be reached now");
        else if (talking) mic.stop();
        else mic.start({ as: "call" });
      },
    },
    list: {
      side: (by) => by < 0 && show("browse"),
      up: () => go(at - 1, 0),
      down: () => go(at + 1, 0),
      pinch: () => show(bots.canCall ? "menu" : "browse"),
    },
    menu: {
      face: 0.7,
      side(by) {
        const options = [...$("bot-menu").children].filter((pill) => !pill.hidden).map((pill) => pill.dataset.do);
        option = options[(options.indexOf(option) + by + options.length) % options.length];
        render();
      },
      down: () => show("browse"),
      pinch() {
        if (option === "message") return dictate();
        if (option === "show") return openCamera();
        call();
      },
    },
    call: {
      face: 0.88,
      status: () => (chat?.state === "sending" ? "Showing" : bots.calling ? "On a call" : "Calling"),
      heard: () => chat?.reply,
      mood: () => (voice() > 0.02 ? "speaking" : "listening"),
      up: () => bots.canShow && bots.calling && openCamera(),
      down: () => views.call.pinch(),
      pinch() {
        mic.stop();
        show("menu");
      },
    },
    camera: {
      down: closeCamera,
      pinch() {
        const picture = camera.take();
        if (!picture) return;
        if (cameraFrom === "menu") return dictate(picture) || show("menu");
        send({ t: "show", picture });
        show("call");
      },
    },
    listen: {
      face: 0.42,
      status: () => (chat?.state === "listening" ? "Listening" : "Getting ready"),
      heard: () => chat?.heard,
      mood: () => "listening",
      down() {
        send({ t: "cancel" });
        mic.stop();
        show("menu");
      },
      pinch() {
        mic.stop();
        show("read");
      },
    },
    read: {
      face: 0.24,
      status: () => ANSWERING[chat?.state],
      heard: () => chat?.heard,
      reply: () => chat?.reply,
      mood: () => ANSWERING[chat?.state] && "thinking",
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

  const mood = () => views[view].mood?.() || (bots.working[at] ? "thinking" : "idle");

  let side = 0;
  let sideAt = 0;
  // Of the picture in pixels. It shrinks only once the glide to a smaller face has ended.
  function sideNow(ms) {
    const wanted = Math.round($("bot-face").clientWidth * Math.min(devicePixelRatio, 2) * views[view].face);
    if (wanted >= side) sideAt = ms;
    if (wanted >= side || ms - sideAt > GLIDE_MS) side = wanted;
    return side;
  }

  let pending = false;
  const faceShows = () => blob && name() !== undefined && !document.hidden && views[view].face;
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
      const isHelperNew = !bots?.names.length;
      if (isHelperNew && known >= 0 && known !== msg.picked) send({ t: "pick", bot: inView });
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
        mic.stop();
        show("read");
      }
      render();
    },

    onTalk(on) {
      talking = on;
      if (on) return render();
      const isShowing = view === "camera" && cameraFrom === "call";
      if (isShowing) camera.close();
      if (isShowing || view === "call" || view === "listen") show("menu");
      else render();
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
