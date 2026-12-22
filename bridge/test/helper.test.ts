import { expect, test } from "bun:test";
import { HELPER_BUSY } from "../src/bridge.ts";
import { sleep, TestClient, testBridge } from "./client.ts";

// What the operating system says: whether the process still runs.
function runs(pid: number) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

test("serves the page and the shared protocol, and nothing else", async () => {
  const base = `http://localhost:${testBridge().port}`;
  expect((await fetch(`${base}/`)).headers.get("content-type")).toContain("text/html");
  for (const path of ["/style.css", "/app.js", "/bots.js", "/blob.js", "/camera.js"]) expect((await fetch(base + path)).status).toBe(200);
  const protocol = await (await fetch(`${base}/protocol.js`)).text();
  expect(protocol).toContain("APP_AUDIO");
  expect(protocol).not.toContain("export type");
  expect((await fetch(`${base}/package.json`)).status).toBe(404);
});

test("a socket without the right key is refused", async () => {
  const base = `http://localhost:${testBridge().port}`;
  const upgrade = { headers: { connection: "Upgrade", upgrade: "websocket", "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==" } };
  expect((await fetch(`${base}/ws`, upgrade)).status).toBe(403);
  expect((await fetch(`${base}/ws?k=wrong-key`, upgrade)).status).toBe(403);
  expect(() => testBridge({ accessKey: "" })).toThrow();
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
  expect((await client.next("notice")).text).toBe("Mac helper stopped. Restarting");
  await client.next("bots");
  const second = bridge.helperPid()!;
  expect(second).not.toBe(pid);
  client.close();
  await sleep(100);
  process.kill(second, "SIGKILL");
  await sleep(1000);
  expect(bridge.helperPid()).toBeUndefined();
});

test("a missing helper gives a notice instead of crashing the bridge", async () => {
  const client = await TestClient.hello(testBridge({ helper: "/nonexistent/mac-helper" }).port);
  expect(await client.next("notice")).toEqual({ t: "notice", text: "Mac helper stopped. Restarting" });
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
