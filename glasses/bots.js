import { createBlob } from "./blob.js";
import { createCamera } from "./camera.js";

// Each swipe of the Neural Band arrives as an arrow key: the gesture and its argument.
export const SWIPES = { ArrowLeft: ["side", -1], ArrowRight: ["side", 1], ArrowUp: ["up"], ArrowDown: ["down"] };
const SCROLL_BY = 0.6;
// The views that show the character, and how large: --bot-scale in style.css.
const FACE_SCALE = { browse: 0.82, menu: 0.7, call: 0.88, listen: 0.42, read: 0.24 };
const GLIDE_MS = 400;
const FRAME_MS = 12; // a timer set this much early still meets the next screen refresh
const STATUS = { sending: "Sending", waiting: "Thinking" };
const UNSENT = ["opening", "listening", "sending"]; // the Mac is still busy with a message

// send(msg): to the bridge. startTalk(kind, picture) and stopTalk(): the wearer's microphone, as a call or as a message,
// which can be about a picture. notice(text): a passing remark.
// problem(text): why there is no bot to show, or null. voice(): how loud the bot is right now, 0 to 1.
export function createBots({ send, startTalk, stopTalk, notice, problem, voice }) {
  const $ = (id) => document.getElementById(id);
  const body = document.body;
  const blob = createBlob($("bot-face"));
  const camera = createCamera($("bot-camera"));
  const looks = new Map(); // by name
  let bots = null;
  let chat = null;
  let at = 0; // index of the bot in view
  let inView = null; // its name, kept while a restarted helper has not found it yet
  let view = "browse";
  let option = "call";
  let cameraFrom = "menu"; // the view the camera was opened from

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
    // Rebuilt only when it changed, so that a scroll is not thrown back to the end.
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

  // Puts another bot in view. The one in view slides out to one side and the next one in from the other.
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

  // What each gesture does in each view. `side` gets -1 for a swipe left and 1 for a swipe right. A gesture a view
  // leaves out does nothing. Every view but the first has a swipe that goes one step back: down, or left where up
  // and down scroll. Going back ends what was going on.
  const views = {
    browse: {
      side: (by) => go(at + by, by),
      down: () => name() !== undefined && show("list"),
      pinch() {
        if (name() === undefined) return;
        if (bots.canCall) return show("menu");
        // Without control of the app there is no menu, and a pinch opens the microphone to whatever call is open there.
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

  // The picture has the pixels the view shows. It gets fewer only once the glide to a smaller view has ended.
  let side = 0;
  let sideAt = 0;
  function sideNow(ms) {
    const wanted = Math.round($("bot-face").clientWidth * Math.min(devicePixelRatio, 2) * FACE_SCALE[view]);
    if (wanted >= side) sideAt = ms;
    if (wanted >= side || ms - sideAt > GLIDE_MS) side = wanted;
    return side;
  }

  // The character is drawn only while a view shows it, and no more often than it moves.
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
      // A restarted helper starts without bots, can list them in another order, and picks its first. The one in view
      // stays, and is picked again.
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
