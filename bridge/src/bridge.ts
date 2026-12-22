import { timingSafeEqual } from "node:crypto";
import { join } from "node:path";
import type { Server, ServerWebSocket, Subprocess } from "bun";
import { HELPER_EXIT_BUSY, TALK, type BotLook, type Bots, type Chat, type HelperCommand, type HelperStatus, type ServerMsg, type TalkKind } from "../../shared/protocol.ts";
import { createRecordParser, MAX_CLIENT_MSG, parseClientMsg, type HelperRecord } from "./parse.ts";

const ROOT = join(import.meta.dir, "..", "..");
const PAGE: Record<string, string> = {
  "/": "index.html",
  "/style.css": "style.css",
  "/app.js": "app.js",
  "/bots.js": "bots.js",
  "/blob.js": "blob.js",
  "/camera.js": "camera.js",
};

const BACKOFF_MIN_MS = 250;
const BACKOFF_MAX_MS = 5000;
const STABLE_RUN_MS = 5000;
const SHORTEST_KEY = 16;
const PLAYER_EXIT_MS = 3000;
// A talk may bring this many times the voice its length allows, and a chunk more, before it is dropped.
const VOICE_SLACK = 4;

export const NO_VIRTUAL_MIC = "No virtual microphone on the Mac";
export const VOICE_FAILED = "The Mac could not play your voice";
export const HELPER_BUSY = "Another Mac helper is already capturing this Mac. Stop it, then reconnect";

export type BridgeOptions = {
  port: number;
  helper: string;
  helperEnv?: Record<string, string>;
  // A socket must carry it as ?k=. The socket is the only way to hear a bot or to talk to it.
  accessKey: string;
  // Command that plays one talk, a WebM/Opus stream on its stdin, into the virtual microphone. Unset: no voice.
  player?: string[];
  // The player gets this long after the last chunk to play out what it has queued before its input closes.
  playerDrainMs?: number;
  // How long the helper keeps running after the last client left, so a reconnect does not restart the capture.
  helperGraceMs?: number;
  log?: (line: string) => void;
};

type Client = { id: number; saidHello: boolean };
type Socket = ServerWebSocket<Client>;
type Proc = Subprocess<"pipe", "pipe", "inherit">;

// What the running helper has told so far, for glasses that connect later.
type Known = { status?: HelperStatus; bots?: Bots; looks?: BotLook[]; chat?: Chat };

// The helper lifecycle. This is the only record of whether a helper exists and why.
// The helper runs only while a client that said hello is connected, plus the grace period.
type HelperState =
  | { at: "stopped" }
  | { at: "running"; proc: Proc; startedAt: number; known: Known }
  | { at: "grace"; proc: Proc; startedAt: number; known: Known; timer: Timer } // nobody watches
  | { at: "stopping"; proc: Proc } // killed. The next start waits for the exit, which frees the capture lock
  | { at: "backoff"; timer: Timer } // died while watched, restart pending
  | { at: "blocked" } // another helper captures this Mac. The next hello tries again
  | { at: "closed" }; // the bridge was stopped

export function startBridge(options: BridgeOptions) {
  if (options.accessKey.length < SHORTEST_KEY) throw new Error(`the access key has fewer than ${SHORTEST_KEY} characters`);
  const log = options.log ?? ((line: string) => console.log(line));
  const graceMs = options.helperGraceMs ?? 10_000;
  const helperCmd = options.helper.endsWith(".ts") ? [process.execPath, options.helper] : [options.helper];
  const clients = new Set<Socket>();
  let helper: HelperState = { at: "stopped" };
  let backoffMs = BACKOFF_MIN_MS;

  const live = () => (helper.at === "running" || helper.at === "grace" ? helper : null);
  const watched = () => [...clients].some((ws) => ws.data.saidHello);
  const send = (ws: Socket, msg: ServerMsg) => void ws.send(JSON.stringify(msg));
  const toAll = (data: string | Uint8Array) => {
    for (const ws of clients) if (ws.data.saidHello) ws.send(data);
  };
  const broadcast = (msg: ServerMsg) => toAll(JSON.stringify(msg));

  function tellHelper(command: HelperCommand) {
    const proc = live()?.proc;
    if (!proc) return;
    proc.stdin.write(JSON.stringify(command) + "\n");
    proc.stdin.flush();
  }

  function onRecord(proc: Proc, record: HelperRecord) {
    if (record.type === "log") return log(`helper: ${record.text.trimEnd()}`);
    const current = live();
    if (current?.proc !== proc) return;
    const { known } = current;
    switch (record.type) {
      case "audio":
        return toAll(record.pcm);
      case "status":
        known.status = record.status;
        return broadcast({ t: "status", ...record.status });
      case "looks":
        known.looks = record.looks;
        return broadcast({ t: "looks", looks: record.looks });
      case "bots":
        if (record.bots.calling !== (known.bots?.calling ?? false)) log(record.bots.calling ? "call open" : "call over");
        known.bots = record.bots;
        return broadcast({ t: "bots", ...record.bots });
      case "chat":
        if (record.chat.state !== known.chat?.state) log(`message: ${record.chat.state}`);
        known.chat = record.chat;
        return broadcast({ t: "chat", ...record.chat });
    }
  }

  function spawnHelper() {
    const startedAt = performance.now();
    let proc: Proc;
    try {
      proc = Bun.spawn(helperCmd, { stdin: "pipe", stdout: "pipe", stderr: "inherit", env: { ...process.env, ...options.helperEnv } });
    } catch (error) {
      log(`cannot start helper ${options.helper}: ${error}`);
      return restartLater(startedAt);
    }
    helper = { at: "running", proc, startedAt, known: {} };
    log(`helper started, pid ${proc.pid}`);
    void (async () => {
      const feed = createRecordParser((record) => onRecord(proc, record));
      try {
        for await (const chunk of proc.stdout) feed(chunk);
      } catch (error) {
        log(`helper stream is broken: ${error}`);
        proc.kill();
      }
      helperExited(proc, await proc.exited);
    })();
  }

  function restartLater(startedAt: number) {
    broadcast({ t: "notice", text: "Mac helper stopped. Restarting" });
    backoffMs = performance.now() - startedAt > STABLE_RUN_MS ? BACKOFF_MIN_MS : Math.min(backoffMs * 2, BACKOFF_MAX_MS);
    log(`restarting helper in ${backoffMs} ms`);
    helper = { at: "backoff", timer: setTimeout(spawnHelper, backoffMs) };
  }

  function helperExited(proc: Proc, code: number) {
    const was = helper;
    if (!("proc" in was) || was.proc !== proc) return;
    log(`helper exited with code ${code}`);
    if (was.at === "stopping") {
      helper = { at: "stopped" };
      helperWanted();
    } else if (was.at === "grace") {
      clearTimeout(was.timer);
      helper = { at: "stopped" };
    } else if (code === HELPER_EXIT_BUSY) {
      helper = { at: "blocked" };
      broadcast({ t: "notice", text: HELPER_BUSY });
    } else {
      restartLater(was.startedAt);
    }
  }

  function helperWanted() {
    if (!watched()) return;
    if (helper.at === "stopped" || helper.at === "blocked") {
      spawnHelper();
    } else if (helper.at === "grace") {
      const { proc, startedAt, known, timer } = helper;
      clearTimeout(timer);
      helper = { at: "running", proc, startedAt, known };
    }
  }

  function helperMaybeUnwanted() {
    if (watched()) return;
    if (helper.at === "running") {
      const { proc } = helper;
      const timer = setTimeout(() => {
        log(`nobody has watched for ${graceMs} ms, stopping the helper`);
        proc.kill();
        helper = { at: "stopping", proc };
      }, graceMs);
      helper = { ...helper, at: "grace", timer };
    } else if (helper.at === "backoff") {
      clearTimeout(helper.timer);
      helper = { at: "stopped" };
    } else if (helper.at === "blocked") {
      helper = { at: "stopped" };
    }
  }

  // The one talk in progress. There is one virtual microphone, so a new talk ends the previous one.
  type Talk = { owner: Socket; kind: TalkKind; proc: Subprocess<"pipe", "ignore", "inherit">; startedAt: number; bytes: number };
  let talk: Talk | null = null;

  const closeVoice = (kind: TalkKind, played: boolean) => tellHelper({ act: kind === "call" ? "call.end" : played ? "message.send" : "message.cancel" });

  // An ended talk whose last words are still playing. A new talk of another kind does not wait for them.
  let closing: Talk | null = null;
  function finishClosing(ended: Talk) {
    if (closing !== ended) return;
    closing = null;
    closeVoice(ended.kind, true);
  }

  function refuseTalk(ws: Socket, text: string) {
    send(ws, { t: "talk", on: false });
    send(ws, { t: "notice", text });
  }

  function startTalk(ws: Socket, kind: TalkKind, picture?: string) {
    if (!options.player) return refuseTalk(ws, NO_VIRTUAL_MIC);
    endTalk();
    let proc: Talk["proc"];
    try {
      proc = Bun.spawn(options.player, { stdin: "pipe", stdout: "ignore", stderr: "inherit" });
    } catch (error) {
      log(`cannot start the voice player: ${error}`);
      return refuseTalk(ws, VOICE_FAILED);
    }
    const mine: Talk = { owner: ws, kind, proc, startedAt: performance.now(), bytes: 0 };
    talk = mine;
    if (closing && closing.kind !== kind) finishClosing(closing);
    closing = null;
    log(`client ${ws.data.id} started a ${kind}`);
    tellHelper(picture ? { act: "message.show", picture } : { act: kind === "call" ? "call.start" : "message.start" });
    send(ws, { t: "talk", on: true });
    // The player ends by itself after the talk. Ending earlier means it could not play.
    proc.exited.then((code) => {
      if (talk !== mine) return;
      talk = null;
      log(`voice player exited with code ${code} during a talk`);
      closeVoice(kind, false);
      send(ws, { t: "talk", on: false });
      send(ws, { t: "notice", text: VOICE_FAILED });
    });
  }

  function endTalk() {
    if (!talk) return;
    const ended = talk;
    const { owner, kind, proc } = ended;
    talk = null;
    closing = ended;
    log(`client ${owner.data.id} ended a ${kind}`);
    send(owner, { t: "talk", on: false });
    // Closing the input at once cuts the last words, and so would hanging up before they played.
    setTimeout(async () => {
      proc.stdin.end();
      const late = setTimeout(() => proc.kill(), PLAYER_EXIT_MS);
      await proc.exited;
      clearTimeout(late);
      finishClosing(ended);
    }, options.playerDrainMs ?? 500);
  }

  function talkAudio(ws: Socket, chunk: Uint8Array) {
    if (talk?.owner !== ws || chunk.byteLength > TALK.maxChunkBytes) return;
    talk.bytes += chunk.byteLength;
    const allowed = (VOICE_SLACK * TALK.bitsPerSecond * (performance.now() - talk.startedAt)) / 8000 + TALK.maxChunkBytes;
    if (talk.bytes > allowed) return endTalk();
    talk.proc.stdin.write(chunk);
    talk.proc.stdin.flush();
  }

  function keyMatches(given: string | null) {
    const want = Buffer.from(options.accessKey);
    const got = Buffer.from(given ?? "");
    return want.length === got.length && timingSafeEqual(want, got);
  }

  async function serveStatic(pathname: string) {
    // The page address carries the access key, so it must never leave in a Referer header.
    const headers = {
      "cache-control": "no-store",
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff",
      "content-security-policy": "default-src 'self'; base-uri 'none'; frame-ancestors 'none'",
    };
    if (pathname === "/protocol.js") {
      const source = await Bun.file(join(ROOT, "shared", "protocol.ts")).text();
      const js = new Bun.Transpiler({ loader: "ts" }).transformSync(source);
      return new Response(js, { headers: { ...headers, "content-type": "text/javascript; charset=utf-8" } });
    }
    const name = PAGE[pathname];
    if (!name) return new Response("not found", { status: 404 });
    return new Response(Bun.file(join(ROOT, "glasses", name)), { headers });
  }

  let nextClientId = 1;
  const server: Server<Client> = Bun.serve<Client, never>({
    port: options.port,
    // This Mac only, which is all a tunnel needs.
    hostname: "127.0.0.1",
    development: false, // its error page shows source and paths
    fetch(req, srv) {
      const { pathname, searchParams } = new URL(req.url);
      if (pathname !== "/ws") return serveStatic(pathname);
      if (!keyMatches(searchParams.get("k"))) return new Response("wrong key", { status: 403 });
      return srv.upgrade(req, { data: { id: nextClientId++, saidHello: false } }) ? undefined : new Response("expected a WebSocket", { status: 400 });
    },
    websocket: {
      maxPayloadLength: MAX_CLIENT_MSG,
      open(ws) {
        clients.add(ws);
        log(`client ${ws.data.id} connected`);
      },
      message(ws, raw) {
        if (typeof raw !== "string") return talkAudio(ws, raw);
        const msg = parseClientMsg(raw);
        if (!msg) return log(`client ${ws.data.id} sent an invalid message`);
        switch (msg.t) {
          case "ping":
            return send(ws, { t: "pong" });
          case "cancel":
            return tellHelper({ act: "message.cancel" });
          case "show":
            if (talk?.owner === ws && talk.kind === "call") tellHelper({ act: "call.show", picture: msg.picture });
            return;
          case "pick":
            return tellHelper({ pick: msg.bot });
          case "talk":
            if (msg.on) startTalk(ws, msg.as, msg.picture);
            else if (talk?.owner === ws) endTalk();
            return;
          case "hello": {
            ws.data.saidHello = true;
            helperWanted();
            // From a helper that is not up yet, all this comes by itself once it is.
            const { status, bots, looks, chat } = live()?.known ?? {};
            if (status) send(ws, { t: "status", ...status });
            if (bots) send(ws, { t: "bots", ...bots });
            if (looks) send(ws, { t: "looks", looks });
            if (chat) send(ws, { t: "chat", ...chat });
          }
        }
      },
      close(ws) {
        clients.delete(ws);
        if (talk?.owner === ws) endTalk();
        log(`client ${ws.data.id} disconnected`);
        helperMaybeUnwanted();
      },
    },
  });

  return {
    port: server.port ?? options.port,
    helperPid: () => ("proc" in helper ? helper.proc.pid : undefined),
    async stop() {
      endTalk();
      const was = helper;
      helper = { at: "closed" };
      if ("timer" in was) clearTimeout(was.timer);
      if ("proc" in was) {
        was.proc.kill();
        await was.proc.exited;
      }
      await server.stop(true);
    },
  };
}
