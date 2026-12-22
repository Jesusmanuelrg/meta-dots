import { expect, test } from "bun:test";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { HELPER_DOWN, HELPER_RESTARTS, NO_VIRTUAL_MIC, VOICE_FAILED } from "../src/bridge.ts";
import { sleep, TestClient, testBridge } from "./client.ts";

function fakePlayer() {
  const heard = join(mkdtempSync(join(tmpdir(), "talk-")), "heard.bin");
  return { heard, player: ["bun", join(import.meta.dir, "..", "dev", "fake-player.ts"), heard] };
}

async function fileBytes(path: string) {
  const deadline = Date.now() + 5000;
  while (!(await Bun.file(path).exists())) {
    if (Date.now() > deadline) throw new Error(`the player never finished writing ${path}`);
    await sleep(20);
  }
  return [...(await Bun.file(path).bytes())];
}

test("a talk reaches the voice player whole and in order, and audio outside a talk does not", async () => {
  const { heard, player } = fakePlayer();
  const client = await TestClient.hello(testBridge({ player }).port);
  client.sendRaw(new Uint8Array([9, 9, 9]));
  client.startTalk("call");
  expect((await client.next("talk")).on).toBe(true);
  client.sendRaw(new Uint8Array([1, 2, 3]));
  client.sendRaw(new Uint8Array([4, 5]));
  client.endTalk();
  expect((await client.next("talk")).on).toBe(false);
  client.sendRaw(new Uint8Array([8, 8]));
  expect(await fileBytes(heard)).toEqual([1, 2, 3, 4, 5]);
});

test("a call is hung up only after the voice has played", async () => {
  const { heard, player } = fakePlayer();
  const client = await TestClient.hello(testBridge({ player }).port);
  await client.next("bots");
  client.startTalk("call");
  await client.through((msg) => msg.t === "bots" && msg.calling);
  client.sendRaw(new Uint8Array([1]));
  client.endTalk();
  await client.through((msg) => msg.t === "bots" && !msg.calling);
  expect(await Bun.file(heard).exists()).toBe(true);
});

test("without a virtual microphone a talk is refused with a notice", async () => {
  const client = await TestClient.hello(testBridge().port);
  client.startTalk("call");
  expect((await client.next("notice")).text).toBe(NO_VIRTUAL_MIC);
});

test("a voice player that dies during a call hangs up and says so", async () => {
  const client = await TestClient.hello(testBridge({ player: ["sh", "-c", "sleep 0.3; exit 3"] }).port);
  await client.next("bots");
  client.startTalk("call");
  await client.through((msg) => msg.t === "bots" && msg.calling);
  const seen = await client.through((msg) => msg.t === "bots" && !msg.calling);
  expect(seen).toContainEqual({ t: "talk", on: false, id: 1 });
  expect([...seen, ...client.waiting()]).toContainEqual({ t: "notice", text: VOICE_FAILED });
});

test("a message whose voice player dies is dropped, not sent", async () => {
  const client = await TestClient.hello(testBridge({ player: ["sh", "-c", "sleep 0.3; exit 3"] }).port);
  await client.next("bots");
  client.startTalk("message");
  const seen = await client.through((msg) => msg.t === "chat" && msg.state === "idle");
  expect(seen.filter((msg) => msg.t === "chat" && msg.state === "waiting")).toEqual([]);
});

test("a talk right after another one leaves neither unfinished", async () => {
  const client = await TestClient.hello(testBridge({ player: ["cat"], playerDrainMs: 300 }).port);
  await client.next("bots");
  client.startTalk("call");
  await client.through((msg) => msg.t === "bots" && msg.calling);
  client.endTalk();
  client.startTalk("message");
  await client.through((msg) => msg.t === "bots" && !msg.calling);
  await client.through((msg) => msg.t === "chat" && msg.state === "listening");
});

test("a client that sends far more voice than its talk can hold loses the talk", async () => {
  const client = await TestClient.hello(testBridge({ player: ["cat"] }).port);
  client.startTalk("call");
  await client.next("talk");
  for (let i = 0; i < 4; i++) client.sendRaw(new Uint8Array(60_000));
  expect((await client.next("talk")).on).toBe(false);
});

test("a talk ends when the helper dies, and none starts until it is back", async () => {
  const bridge = testBridge({ player: ["cat"] });
  const client = await TestClient.hello(bridge.port);
  await client.next("bots");
  client.startTalk("call");
  await client.through((msg) => msg.t === "bots" && msg.calling);
  process.kill(bridge.helperPid()!, "SIGKILL");
  const seen = await client.through((msg) => msg.t === "notice" && msg.text === HELPER_RESTARTS);
  expect(seen).toContainEqual({ t: "talk", on: false, id: 1 });
  client.startTalk("call");
  expect(await client.next("talk")).toEqual({ t: "talk", on: false, id: 2 });
  expect((await client.next("notice")).text).toBe(HELPER_DOWN);
  await client.next("bots");
  client.startTalk("call");
  expect(await client.next("talk")).toEqual({ t: "talk", on: true, id: 3 });
});

test("a message that another one follows at once is still sent", async () => {
  const bridge = testBridge({ player: ["cat"], playerDrainMs: 300 });
  const [first, second] = [await TestClient.hello(bridge.port), await TestClient.hello(bridge.port)];
  await first.next("bots");
  first.startTalk("message");
  await first.through((msg) => msg.t === "chat" && msg.state === "listening");
  first.endTalk();
  second.startTalk("message");
  await first.through((msg) => msg.t === "chat" && msg.state === "replied");
});

test("the end of an earlier talk does not end the one going on", async () => {
  const { heard, player } = fakePlayer();
  const client = await TestClient.hello(testBridge({ player }).port);
  client.send({ t: "talk", on: true, id: 7, as: "call" });
  client.send({ t: "talk", on: false, id: 6 });
  client.sendRaw(new Uint8Array([1, 2]));
  client.send({ t: "talk", on: false, id: 7 });
  expect(await fileBytes(heard)).toEqual([1, 2]);
});
