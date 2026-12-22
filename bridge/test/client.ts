// A pair of glasses for the tests: a real WebSocket to a real bridge, with the stand-in helper behind it.
import { afterEach } from "bun:test";
import { join } from "node:path";
import type { ClientMsg, ServerMsg } from "../../shared/protocol.ts";
import { startBridge, type BridgeOptions } from "../src/bridge.ts";

const KEY = "a-key-for-the-tests";
export const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

type Received = ServerMsg | { t: "audio"; bytes: number };

const cleanup: (() => unknown)[] = [];
afterEach(async () => {
  for (const fn of cleanup.splice(0).reverse()) await fn();
});

export function testBridge(extra: Partial<BridgeOptions> = {}) {
  const bridge = startBridge({ port: 0, helper: join(import.meta.dir, "..", "dev", "fake-helper.ts"), accessKey: KEY, playerDrainMs: 10, log: () => {}, ...extra });
  cleanup.push(() => bridge.stop());
  return bridge;
}

export class TestClient {
  private inbox: Received[] = [];
  private wake: (() => void) | null = null;
  private constructor(private ws: WebSocket) {
    ws.binaryType = "arraybuffer";
    ws.onmessage = (event) => {
      this.inbox.push(typeof event.data === "string" ? JSON.parse(event.data) : { t: "audio", bytes: event.data.byteLength });
      this.wake?.();
    };
  }

  static connect(port: number) {
    return new Promise<TestClient>((resolve, reject) => {
      const ws = new WebSocket(`ws://localhost:${port}/ws?k=${KEY}`);
      const client = new TestClient(ws);
      cleanup.push(() => ws.close());
      ws.onopen = () => resolve(client);
      ws.onerror = () => reject(new Error("WebSocket failed"));
    });
  }

  static async hello(port: number) {
    const client = await TestClient.connect(port);
    client.send({ t: "hello" });
    return client;
  }

  send(msg: ClientMsg) {
    this.ws.send(JSON.stringify(msg));
  }

  sendRaw(data: string | Uint8Array) {
    this.ws.send(data);
  }

  // Every message up to and including the first one that matches, in arrival order.
  async through(matches: (msg: Received) => boolean) {
    const deadline = Date.now() + 5000;
    const seen: Received[] = [];
    for (;;) {
      while (this.inbox.length) {
        seen.push(this.inbox.shift()!);
        if (matches(seen.at(-1)!)) return seen;
      }
      const left = deadline - Date.now();
      if (left <= 0) throw new Error(`no matching message within 5 s, got ${JSON.stringify(seen).slice(0, 500)}`);
      await new Promise<void>((resolve) => {
        const timer = setTimeout(resolve, left);
        this.wake = () => (clearTimeout(timer), resolve());
      });
    }
  }

  // The next message of the given type. Other types before it are dropped.
  async next<T extends Received["t"]>(t: T) {
    return (await this.through((msg) => msg.t === t)).at(-1) as Extract<Received, { t: T }>;
  }

  waiting() {
    return [...this.inbox];
  }

  close() {
    this.ws.close();
  }
}
