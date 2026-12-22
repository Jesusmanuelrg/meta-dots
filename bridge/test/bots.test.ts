import { expect, test } from "bun:test";
import { LOOK, PICTURE } from "../../shared/protocol.ts";
import { parseBots, parseClientMsg } from "../src/parse.ts";
import { TestClient, testBridge } from "./client.ts";

test("the glasses hear which bots there are and what each looks like, and pick one by name", async () => {
  const client = await TestClient.hello(testBridge().port);
  expect(await client.next("bots")).toEqual({ t: "bots", app: "Fake Bots", names: ["Ada", "Bo", "Cy"], picked: 0, working: [false, true, false], calling: false, canCall: true, canShow: true });
  const { looks } = await client.next("looks");
  expect(looks.map((look) => [look.name, look.color, look.outline.length, look.eyes.length])).toEqual([
    ["Ada", "#e8442e", LOOK.angles, 2],
    ["Bo", "#3b6cf6", LOOK.angles, 2],
    ["Cy", "#111111", LOOK.angles, 2],
  ]);
  client.send({ t: "pick", bot: "Cy" });
  expect((await client.next("bots")).picked).toBe(2);
  client.send({ t: "pick", bot: "Nobody" });
  client.send({ t: "pick", bot: "Ada" });
  expect((await client.next("bots")).picked).toBe(0);
});

test("what the app plays reaches the glasses as audio", async () => {
  const client = await TestClient.hello(testBridge().port);
  await client.next("bots");
  client.send({ t: "pick", bot: "Bo" });
  expect((await client.next("audio")).bytes).toBe(480);
});

test("glasses that connect later hear the bots as they are now", async () => {
  const bridge = testBridge();
  const first = await TestClient.hello(bridge.port);
  await first.next("looks");
  first.send({ t: "pick", bot: "Bo" });
  await first.next("bots");
  const second = await TestClient.hello(bridge.port);
  expect((await second.next("bots")).picked).toBe(1);
  expect((await second.next("looks")).looks.length).toBe(3);
});

test("a call opens with the picked bot, and the end of the talk or a lost connection closes it", async () => {
  const bridge = testBridge({ player: ["cat"] });
  const watcher = await TestClient.hello(bridge.port);
  const talker = await TestClient.hello(bridge.port);
  await talker.next("bots");
  talker.send({ t: "pick", bot: "Bo" });
  talker.send({ t: "talk", on: true, as: "call" });
  const called = await watcher.through((msg) => msg.t === "bots" && msg.calling);
  expect(called.at(-1)).toMatchObject({ calling: true, picked: 1 });
  talker.send({ t: "talk", on: false });
  await watcher.through((msg) => msg.t === "bots" && !msg.calling);

  talker.send({ t: "talk", on: true, as: "call" });
  await watcher.through((msg) => msg.t === "bots" && msg.calling);
  talker.close();
  await watcher.through((msg) => msg.t === "bots" && !msg.calling);
});

test("a message is dictated to the picked bot, sent when the talk ends, and answered as text", async () => {
  const client = await TestClient.hello(testBridge({ player: ["cat"] }).port);
  await client.next("bots");
  client.send({ t: "pick", bot: "Bo" });
  client.send({ t: "talk", on: true, as: "message" });
  expect((await client.next("chat")).state).toBe("opening");
  expect(await client.next("chat")).toEqual({ t: "chat", state: "listening", bot: "Bo", heard: "hello", reply: "", thread: [] });
  client.send({ t: "talk", on: false });
  const seen = await client.through((msg) => msg.t === "chat" && msg.state === "replied");
  expect(seen.at(-1)).toMatchObject({ bot: "Bo", heard: "hello", reply: "Bo here", thread: [{ from: "me", text: "hello" }, { from: "bot", text: "Bo here" }] });
  expect(seen.filter((msg) => msg.t === "bots" && msg.calling)).toEqual([]);

  client.send({ t: "cancel" });
  expect((await client.next("chat")).state).toBe("idle");
});

test("a picture opens a message, and goes to the bot of an open call only from the one who is calling", async () => {
  const bridge = testBridge({ player: ["cat"] });
  const [client, other] = [await TestClient.hello(bridge.port), await TestClient.hello(bridge.port)];
  const picture = Buffer.from([0xff, 0xd8, 0xff, 0xe0]).toString("base64");
  await client.next("bots");
  client.send({ t: "talk", on: true, as: "message", picture });
  await client.through((msg) => msg.t === "chat" && msg.state === "listening");
  client.send({ t: "talk", on: true, as: "call" });
  await client.through((msg) => msg.t === "bots" && msg.calling);
  await other.through((msg) => msg.t === "bots" && msg.calling);
  other.send({ t: "show", picture });
  other.send({ t: "ping" });
  expect((await other.through((msg) => msg.t === "pong")).filter((msg) => msg.t === "chat" && msg.heard === "a picture")).toEqual([]);
  client.send({ t: "show", picture });
  await client.through((msg) => msg.t === "chat" && msg.reply === "Ada sees it");
});

test("what is not a JPEG, or is too large, is not taken for a picture", () => {
  const show = (picture: unknown) => parseClientMsg(JSON.stringify({ t: "show", picture }));
  expect(show("/9j/4AAQ")).toEqual({ t: "show", picture: "/9j/4AAQ" });
  for (const bad of ["iVBORw0KGgo", "/9j/ not base64", `/9j/${"A".repeat(PICTURE.maxBase64)}`, 7, undefined]) expect(show(bad)).toBeNull();
  expect(parseClientMsg(JSON.stringify({ t: "talk", on: true, as: "call", picture: "/9j/4AAQ" }))).toBeNull();
});

test("a bots record that names a bot outside its list is refused", () => {
  const none = { app: "", names: [], picked: -1, working: [], calling: false, canCall: false, canShow: false };
  expect(() => parseBots(JSON.stringify({ ...none, app: "A", names: ["x"], working: [false], picked: 1 }))).toThrow();
  expect(parseBots(JSON.stringify(none))).toEqual(none);
});
