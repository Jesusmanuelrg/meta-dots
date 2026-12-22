import { CHAT_STATES, LOOK, PICTURE, RECORD, type ClientMsg, type ServerMsg } from "../../shared/protocol.ts";

// What the helper tells and the glasses get as it is. The last one of each kind holds until the next.
export type Told = Extract<ServerMsg, { t: "status" | "bots" | "looks" | "chat" }>;
export type HelperRecord = Told | { t: "log"; text: string } | { t: "audio"; pcm: Uint8Array };

const MAX_RECORD_BYTES = 8 * 1024 * 1024;
const RECORD_HEADER_BYTES = 5;
export const MAX_CLIENT_MSG = PICTURE.maxBase64 + 100;

function parseStatus(json: string): Told {
  const { needs } = JSON.parse(json);
  if (needs !== null && needs !== "Screen Recording" && needs !== "Accessibility") throw new Error("invalid status record");
  return { t: "status", needs };
}

function parseBots(json: string): Told {
  const v = JSON.parse(json);
  const ok =
    typeof v?.app === "string" &&
    Array.isArray(v.names) &&
    v.names.every((name: unknown) => typeof name === "string") &&
    Number.isInteger(v.picked) &&
    v.picked >= -1 &&
    v.picked < v.names.length &&
    Array.isArray(v.working) &&
    v.working.length === v.names.length &&
    v.working.every((flag: unknown) => typeof flag === "boolean") &&
    typeof v.calling === "boolean" &&
    typeof v.canCall === "boolean" &&
    typeof v.canShow === "boolean" &&
    typeof v.handsOff === "boolean";
  if (!ok) throw new Error("invalid bots record");
  return { t: "bots", ...v };
}

const isPng = (v: unknown) => typeof v === "string" && v.length <= LOOK.maxSkinBase64 && /^iVBORw0KGgo[A-Za-z0-9+/]*=*$/.test(v);

function parseLooks(json: string): Told {
  const v = JSON.parse(json);
  const numbers = (list: unknown[]) => list.every((n) => typeof n === "number" && Number.isFinite(n));
  const ok =
    Array.isArray(v) &&
    v.every(
      (look) =>
        typeof look?.name === "string" &&
        /^#[0-9a-f]{6}$/.test(look.color) &&
        Array.isArray(look.outline) &&
        look.outline.length === LOOK.angles &&
        numbers(look.outline) &&
        Array.isArray(look.eyes) &&
        look.eyes.length <= 2 &&
        look.eyes.every((e: any) => numbers([e?.x, e?.y, e?.length, e?.width, e?.angle])) &&
        typeof look.darkEyes === "boolean" &&
        (look.skin === undefined || isPng(look.skin)),
    );
  if (!ok) throw new Error("invalid looks record");
  return { t: "looks", looks: v };
}

function parseChat(json: string): Told {
  const v = JSON.parse(json);
  const line = (l: any) => ["me", "bot", "note"].includes(l?.from) && typeof l.text === "string";
  const ok =
    CHAT_STATES.includes(v?.state) &&
    [v.bot, v.heard, v.reply].every((field) => typeof field === "string") &&
    Array.isArray(v.thread) &&
    v.thread.every(line);
  if (!ok) throw new Error("invalid chat record");
  return { t: "chat", ...v };
}

function parseHelperRecord(type: number, body: Buffer): HelperRecord {
  if (type === RECORD.audio) return { t: "audio", pcm: body };
  const text = body.toString();
  if (type === RECORD.log) return { t: "log", text };
  if (type === RECORD.status) return parseStatus(text);
  if (type === RECORD.bots) return parseBots(text);
  if (type === RECORD.chat) return parseChat(text);
  if (type === RECORD.looks) return parseLooks(text);
  throw new Error(`unknown helper record type ${type}`);
}

export function createRecordParser(onRecord: (record: HelperRecord) => void) {
  let pending: Buffer = Buffer.alloc(0);
  return (chunk: Uint8Array) => {
    pending = pending.length ? Buffer.concat([pending, chunk]) : Buffer.from(chunk);
    while (pending.length >= RECORD_HEADER_BYTES) {
      const bodyLength = pending.readUInt32LE(0);
      if (bodyLength > MAX_RECORD_BYTES) throw new Error(`record of ${bodyLength} bytes`);
      const end = RECORD_HEADER_BYTES + bodyLength;
      if (pending.length < end) return;
      onRecord(parseHelperRecord(pending.readUInt8(4), pending.subarray(RECORD_HEADER_BYTES, end)));
      pending = pending.subarray(end);
    }
  };
}

const isJpeg = (v: unknown): v is string => typeof v === "string" && v.length <= PICTURE.maxBase64 && /^\/9j\/[A-Za-z0-9+/]*=*$/.test(v);

export function parseClientMsg(raw: string): ClientMsg | null {
  if (raw.length > MAX_CLIENT_MSG) return null;
  let v: any;
  try {
    v = JSON.parse(raw);
  } catch {
    return null;
  }
  if (v?.t === "hello" || v?.t === "cancel" || v?.t === "ping") return { t: v.t };
  if (v?.t === "pick" && typeof v.bot === "string" && v.bot.length <= 200) return { t: "pick", bot: v.bot };
  if (v?.t === "show" && isJpeg(v.picture)) return { t: "show", picture: v.picture };
  if (v?.t !== "talk" || !Number.isSafeInteger(v.id)) return null;
  if (v.on === false) return { t: "talk", on: false, id: v.id };
  if (v.on !== true) return null;
  if (v.as === "message" && isJpeg(v.picture)) return { t: "talk", on: true, id: v.id, as: "message", picture: v.picture };
  if ((v.as === "call" || v.as === "message") && v.picture === undefined) return { t: "talk", on: true, id: v.id, as: v.as };
  return null;
}
