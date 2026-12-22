import { timingSafeEqual } from "node:crypto";
import { join } from "node:path";
import type { Server, ServerWebSocket, Subprocess } from "bun";
import { HELPER_EXIT_BUSY, TALK, type ClientMsg, type HelperCommand, type ServerMsg } from "../../shared/protocol.ts";
import { createRecordParser, MAX_CLIENT_MSG, parseClientMsg, type HelperRecord, type Told } from "./parse.ts";

const ROOT = join(import.meta.dir, "..", "..");
const PAGE: Record<string, string> = {
  "/": "index.html",
  "/style.css": "style.css",
  "/app.js": "app.js",
  "/bots.js": "bots.js",
  "/blob.js": "blob.js",
  "/camera.js": "camera.js",
  "/mic.js": "mic.js",
  "/sound.js": "sound.js",
};

const BACKOFF_MIN_MS = 250;
const BACKOFF_MAX_MS = 5000;
const STABLE_RUN_MS = 5000;
const SHORTEST_KEY = 16;
const PLAYER_EXIT_MS = 3000;
// A talk may bring this many times the voice that fits its length, and one chunk, before it is taken for a flood.
const VOICE_ALLOWANCE = 4;

export const NO_VIRTUAL_MIC = "No virtual microphone on the Mac";
export const VOICE_FAILED = "The Mac could not play your voice";
export const HELPER_DOWN = "The Mac helper is not running";
export const HELPER_RESTARTS = "Mac helper stopped. Restarting";
export const HELPER_BUSY = "Another Mac helper is already capturing this Mac. Stop it, then reconnect";

export type BridgeOptions = {
  port: number;
  helper: string;
  helperEnv?: Record<string, string>;
  accessKey: string;
  player?: string[];
  playerDrainMs?: number;
  helperGraceMs?: number;
  log?: (line: string) => void;
};

type Client = { id: number; saidHello: boolean };
type Socket = ServerWebSocket<Client>;
type Proc = Subprocess<"pipe", "pipe", "inherit">;

type Known = Map<Told["t"], Told>;

type HelperState =
  | { at: "stopped" }
  | { at: "running"; proc: Proc; startedAt: number; known: Known }
  | { at: "grace"; proc: Proc; startedAt: number; known: Known; timer: Timer }
  | { at: "stopping"; proc: Proc }
  | { at: "backoff"; timer: Timer }
  | { at: "closed" };

export function startBridge(options: BridgeOptions) {
  if (options.accessKey.length < SHORTEST_KEY) throw new Error(`the access key has fewer than ${SHORTEST_KEY} characters`);
  const log = options.log ?? ((line: string) => console.log(line));
  const graceMs = options.helperGraceMs ?? 10_000;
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
    if (record.t === "log") return log(`helper: ${record.text.trimEnd()}`);
    const current = live();
    if (current?.proc !== proc) return;
    if (record.t === "audio") return toAll(record.pcm);
    const before = current.known.get(record.t);
    if (record.t === "bots" && record.calling !== (before?.t === "bots" && before.calling)) log(record.calling ? "call open" : "call over");
    if (record.t === "chat" && record.state !== (before?.t === "chat" && before.state)) log(`message: ${record.state}`);
    current.known.set(record.t, record);
    broadcast(record);
  }

  function spawnHelper() {
    const startedAt = performance.now();
    let proc: Proc;
    try {
      proc = Bun.spawn([options.helper], { stdin: "pipe", stdout: "pipe", stderr: "inherit", env: { ...process.env, ...options.helperEnv } });
    } catch (error) {
      log(`cannot start helper ${options.helper}: ${error}`);
      return restartLater(startedAt);
    }
    helper = { at: "running", proc, startedAt, known: new Map() };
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
    broadcast({ t: "notice", text: HELPER_RESTARTS });
    backoffMs = performance.now() - startedAt > STABLE_RUN_MS ? BACKOFF_MIN_MS : Math.min(backoffMs * 2, BACKOFF_MAX_MS);
    log(`restarting helper in ${backoffMs} ms`);
    helper = { at: "backoff", timer: setTimeout(spawnHelper, backoffMs) };
  }

  function helperExited(proc: Proc, code: number) {
    const was = helper;
    if (!("proc" in was) || was.proc !== proc) return;
    log(`helper exited with code ${code}`);
    dropTalk();
    if (was.at === "stopping") {
      helper = { at: "stopped" };
      helperWanted();
    } else if (was.at === "grace") {
      clearTimeout(was.timer);
      helper = { at: "stopped" };
    } else if (code === HELPER_EXIT_BUSY) {
      helper = { at: "stopped" };
      broadcast({ t: "notice", text: HELPER_BUSY });
    } else {
      restartLater(was.startedAt);
    }
  }

  function helperWanted() {
    if (!watched()) return;
    if (helper.at === "stopped") {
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
    }
  }

  type TalkStart = Extract<ClientMsg, { t: "talk"; on: true }>;
  type Talk = TalkStart & { owner: Socket; player: Subprocess<"pipe", "ignore", "inherit">; startedAt: number; bytes: number };
  let talk: Talk | null = null;
  let playingOut: Talk | null = null;

  function tellOwner({ owner, id }: Talk, on: boolean, notice?: string) {
    send(owner, { t: "talk", on, id });
    if (notice) send(owner, { t: "notice", text: notice });
  }

  function startTalk(owner: Socket, start: TalkStart) {
    const refuse = (text: string) => {
      send(owner, { t: "talk", on: false, id: start.id });
      send(owner, { t: "notice", text });
    };
    if (!options.player) return refuse(NO_VIRTUAL_MIC);
    if (!live()) return refuse(HELPER_DOWN);
    endTalk();
    let player: Talk["player"];
    try {
      player = Bun.spawn(options.player, { stdin: "pipe", stdout: "ignore", stderr: "inherit" });
    } catch (error) {
      log(`cannot start the voice player: ${error}`);
      return refuse(VOICE_FAILED);
    }
    const mine: Talk = { ...start, owner, player, startedAt: performance.now(), bytes: 0 };
    talk = mine;
    // A call right after a call goes on in the open one. Anything else closes the one before first.
    if (playingOut?.as === "call" && start.as === "call") playingOut = null;
    else if (playingOut) playedOut(playingOut);
    log(`client ${owner.data.id} started a ${start.as}`);
    if (start.as === "call") tellHelper({ act: "call.start" });
    else tellHelper(start.picture ? { act: "message.show", picture: start.picture } : { act: "message.start" });
    tellOwner(mine, true);
    player.exited.then((code) => {
      if (talk !== mine) return;
      talk = null;
      log(`voice player exited with code ${code} during a talk`);
      tellHelper({ act: start.as === "call" ? "call.end" : "message.cancel" });
      tellOwner(mine, false, VOICE_FAILED);
    });
  }

  function endTalk() {
    if (!talk) return;
    const ended = talk;
    talk = null;
    playingOut = ended;
    log(`client ${ended.owner.data.id} ended a ${ended.as}`);
    tellOwner(ended, false);
    // Closing the input at once cuts the last words, and so would hanging up before they played.
    setTimeout(async () => {
      ended.player.stdin.end();
      const late = setTimeout(() => ended.player.kill(), PLAYER_EXIT_MS);
      await ended.player.exited;
      clearTimeout(late);
      playedOut(ended);
    }, options.playerDrainMs ?? 500);
  }

  function playedOut(ended: Talk) {
    if (playingOut !== ended) return;
    playingOut = null;
    tellHelper({ act: ended.as === "call" ? "call.end" : "message.send" });
  }

  function dropTalk() {
    playingOut = null;
    if (!talk) return;
    const dropped = talk;
    talk = null;
    dropped.player.kill();
    tellOwner(dropped, false);
  }

  function talkAudio(ws: Socket, chunk: Uint8Array) {
    if (talk?.owner !== ws || chunk.byteLength > TALK.maxChunkBytes) return;
    talk.bytes += chunk.byteLength;
    const allowed = (VOICE_ALLOWANCE * TALK.bitsPerSecond * (performance.now() - talk.startedAt)) / 8000 + TALK.maxChunkBytes;
    if (talk.bytes > allowed) return endTalk();
    talk.player.stdin.write(chunk);
    talk.player.stdin.flush();
  }

  function keyMatches(given: string | null) {
    const want = Buffer.from(options.accessKey);
    const got = Buffer.from(given ?? "");
    return want.length === got.length && timingSafeEqual(want, got);
  }

  async function serveStatic(pathname: string) {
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
            if (talk?.owner === ws && talk.as === "call") tellHelper({ act: "call.show", picture: msg.picture });
            return;
          case "pick":
            return tellHelper({ pick: msg.bot });
          case "talk":
            if (msg.on) startTalk(ws, msg);
            else if (talk?.owner === ws && talk.id === msg.id) endTalk();
            return;
          case "hello":
            ws.data.saidHello = true;
            helperWanted();
            for (const told of live()?.known.values() ?? []) send(ws, told);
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
