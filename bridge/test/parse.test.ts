import { expect, test } from "bun:test";
import { createRecordParser, type HelperRecord } from "../src/parse.ts";
import { LOOK, RECORD } from "../../shared/protocol.ts";

function parsed(skin?: string) {
  const look = { name: "Ada", color: "#e8442e", outline: Array(LOOK.angles).fill(0.7), eyes: [], darkEyes: true, skin };
  const body = Buffer.from(JSON.stringify([look]));
  const head = Buffer.alloc(5);
  head.writeUInt32LE(body.length);
  head[4] = RECORD.looks;
  const records: HelperRecord[] = [];
  createRecordParser((record) => records.push(record))(Buffer.concat([head, body]));
  return records;
}

test("a look may carry a skin, which must be a PNG of a sensible size", () => {
  expect(parsed()).toHaveLength(1);
  expect(parsed("iVBORw0KGgoAAAA=")).toMatchObject([{ looks: [{ skin: "iVBORw0KGgoAAAA=" }] }]);
  expect(() => parsed("/9j/4AAQ")).toThrow();
  expect(() => parsed(`iVBORw0KGgo${"A".repeat(LOOK.maxSkinBase64)}`)).toThrow();
});
