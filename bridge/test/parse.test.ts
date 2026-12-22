import { expect, test } from "bun:test";
import { LOOK, PICTURE, RECORD } from "../../shared/protocol.ts";
import { createRecordParser, parseClientMsg, type HelperRecord } from "../src/parse.ts";

function record(type: keyof typeof RECORD, body: object | string) {
  const bytes = Buffer.from(typeof body === "string" ? body : JSON.stringify(body));
  const head = Buffer.alloc(5);
  head.writeUInt32LE(bytes.length);
  head[4] = RECORD[type];
  return Buffer.concat([head, bytes]);
}

function parsed(chunks: Uint8Array[]) {
  const records: HelperRecord[] = [];
  const feed = createRecordParser((one) => records.push(one));
  for (const chunk of chunks) feed(chunk);
  return records;
}

test("records are read however the stream is cut", () => {
  const stream = Buffer.concat([record("log", "one"), record("status", { needs: null }), record("log", "")]);
  const all: HelperRecord[] = [{ t: "log", text: "one" }, { t: "status", needs: null }, { t: "log", text: "" }];
  expect(parsed([stream])).toEqual(all);
  expect(parsed([...stream].map((byte) => Uint8Array.of(byte)))).toEqual(all);
});

test("a look may carry a skin, which must be a PNG of a sensible size", () => {
  const look = (skin?: string) => parsed([record("looks", [{ name: "Ada", color: "#e8442e", outline: Array(LOOK.angles).fill(0.7), eyes: [], darkEyes: true, skin }])]);
  expect(look()).toHaveLength(1);
  expect(look("iVBORw0KGgoAAAA=")).toMatchObject([{ looks: [{ skin: "iVBORw0KGgoAAAA=" }] }]);
  expect(() => look("/9j/4AAQ")).toThrow();
  expect(() => look(`iVBORw0KGgo${"A".repeat(LOOK.maxSkinBase64)}`)).toThrow();
});

test("a bots record that picks a bot outside its list is refused", () => {
  const bots = (picked: number) => parsed([record("bots", { app: "A", names: ["x"], picked, working: [false], calling: false, canCall: false, canShow: false, handsOff: false })]);
  expect(bots(0)).toMatchObject([{ picked: 0 }]);
  expect(bots(-1)).toMatchObject([{ picked: -1 }]);
  expect(() => bots(1)).toThrow();
});

test("what is not a JPEG, or is too large, is not taken for a picture", () => {
  const show = (picture: unknown) => parseClientMsg(JSON.stringify({ t: "show", picture }));
  expect(show("/9j/4AAQ")).toEqual({ t: "show", picture: "/9j/4AAQ" });
  for (const bad of ["iVBORw0KGgo", "/9j/ not base64", `/9j/${"A".repeat(PICTURE.maxBase64)}`, 7, undefined]) expect(show(bad)).toBeNull();
});
