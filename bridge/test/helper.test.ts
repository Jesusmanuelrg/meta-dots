import { expect, test } from "bun:test";
import { HELPER_BUSY, HELPER_RESTARTS } from "../src/bridge.ts";
import { KEY, sleep, TestClient, testBridge } from "./client.ts";

function runs(pid: number) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

test("serves the page with everything it loads, and nothing else", async () => {
  const base = `http://localhost:${testBridge().port}`;
  const get = async (path: string) => {
    const answer = await fetch(base + path);
    expect([path, answer.status]).toEqual([path, 200]);
    expect(answer.headers.get("referrer-policy")).toBe("no-referrer"); // the address carries the access key
    expect(answer.headers.get("content-security-policy")).toContain("default-src 'self'");
    return answer.text();
  };
  const loaded = new Set(["/"]);
  for (const path of loaded) {
    for (const [, file] of (await get(path)).matchAll(/(?:from |src=|href=)"(?:\.\/)?([\w.]+)"/g)) loaded.add(`/${file}`);
  }
  expect([...loaded]).toEqual(expect.arrayContaining(["/style.css", "/app.js", "/protocol.js"]));
  expect((await fetch(`${base}/package.json`)).status).toBe(404);
});

test("a socket without the right key is refused", async () => {
  const base = `http://localhost:${testBridge().port}`;
  const upgrade = { headers: { connection: "Upgrade", upgrade: "websocket", "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==" } };
  expect((await fetch(`${base}/ws`, upgrade)).status).toBe(403);
  expect((await fetch(`${base}/ws?k=wrong-key`, upgrade)).status).toBe(403);
  expect((await fetch(`${base}/ws?k=${KEY.replace(/.$/, "x")}`, upgrade)).status).toBe(403);
  expect(() => testBridge({ accessKey: "k".repeat(15) })).toThrow();
});

test("invalid messages are ignored and the connection stays up", async () => {
  const client = await TestClient.hello(testBridge().port);
  for (const junk of ["not json", '{"t":"pick"}', '{"t":"talk","on":true,"as":"shout"}', "null"]) client.sendRaw(junk);
  client.send({ t: "ping" });
  await client.next("pong");
});

test("no helper runs until a client says hello", async () => {
  const bridge = testBridge();
  const client = await TestClient.connect(bridge.port);
  await sleep(300);
  expect(bridge.helperPid()).toBeUndefined();
  client.send({ t: "hello" });
  expect((await client.next("status")).needs).toBeNull();
  expect(runs(bridge.helperPid()!)).toBe(true);
});

test("the helper survives a reconnect inside the grace period and stops after it", async () => {
  const bridge = testBridge({ helperGraceMs: 500 });
  const first = await TestClient.hello(bridge.port);
  await first.next("bots");
  const pid = bridge.helperPid()!;
  first.close();
  await sleep(200);
  const second = await TestClient.hello(bridge.port);
  await second.next("bots");
  await sleep(600);
  expect(bridge.helperPid()).toBe(pid);
  second.close();
  await sleep(1000);
  expect(runs(pid)).toBe(false);
  expect(bridge.helperPid()).toBeUndefined();
});

test("a helper that crashes is restarted with a notice, and not when nobody watches", async () => {
  const bridge = testBridge();
  const client = await TestClient.hello(bridge.port);
  await client.next("bots");
  const pid = bridge.helperPid()!;
  process.kill(pid, "SIGKILL");
  expect((await client.next("notice")).text).toBe(HELPER_RESTARTS);
  await client.next("bots");
  const second = bridge.helperPid()!;
  expect(second).not.toBe(pid);
  client.close();
  await sleep(100);
  process.kill(second, "SIGKILL");
  await sleep(1600);
  expect(bridge.helperPid()).toBeUndefined();
});

test("a missing helper gives a notice instead of crashing the bridge", async () => {
  const client = await TestClient.hello(testBridge({ helper: "/nonexistent/mac-helper" }).port);
  expect(await client.next("notice")).toEqual({ t: "notice", text: HELPER_RESTARTS });
});

test("a helper that finds another one capturing is not restarted until the next hello", async () => {
  const bridge = testBridge({ helperEnv: { FAKE_BUSY: "1" } });
  const client = await TestClient.hello(bridge.port);
  expect((await client.next("notice")).text).toBe(HELPER_BUSY);
  await sleep(1000);
  expect(client.waiting()).toEqual([]);
  client.send({ t: "hello" });
  expect((await client.next("notice")).text).toBe(HELPER_BUSY);
});
