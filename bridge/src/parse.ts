// The boundaries: records from the helper and messages from the glasses. Everything past these functions trusts the types.
import { CHAT_STATES, LOOK, PICTURE, RECORD, type BotLook, type Bots, type Chat, type ClientMsg, type HelperStatus } from "../../shared/protocol.ts";

export type HelperRecord =
  | { type: "status"; status: HelperStatus }
  | { type: "log"; text: string }
  | { type: "bots"; bots: Bots }
  | { type: "chat"; chat: Chat }
  | { type: "looks"; looks: BotLook[] }
  | { type: "audio"; pcm: Uint8Array };

const MAX_RECORD_BYTES = 8 * 1024 * 1024;
const RECORD_HEADER_BYTES = 5;
export const MAX_CLIENT_MSG = PICTURE.maxBase64 + 100;
const text = new TextDecoder();

function parseStatus(json: string): HelperStatus {
  const { needs } = JSON.parse(json);
  if (needs !== null && needs !== "Screen Recording" && needs !== "Accessibility") throw new Error("invalid status record");
  return { needs };
}

export function parseBots(json: string): Bots {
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
    typeof v.canShow === "boolean";
  if (!ok) throw new Error("invalid bots record");
  return v;
}

const isPng = (v: unknown) => typeof v === "string" && v.length <= LOOK.maxSkinBase64 && /^iVBORw0KGgo[A-Za-z0-9+/]*=*$/.test(v);

function parseLooks(json: string): BotLook[] {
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
  return v;
}

function parseChat(json: string): Chat {
  const v = JSON.parse(json);
  const line = (l: any) => ["me", "bot", "note"].includes(l?.from) && typeof l.text === "string";
  const ok =
    CHAT_STATES.includes(v?.state) &&
    [v.bot, v.heard, v.reply].every((field) => typeof field === "string") &&
    Array.isArray(v.thread) &&
    v.thread.every(line);
  if (!ok) throw new Error("invalid chat record");
  return v;
}

function parseHelperRecord(type: number, body: Buffer): HelperRecord {
  if (type === RECORD.status) return { type: "status", status: parseStatus(text.decode(body)) };
  if (type === RECORD.log) return { type: "log", text: text.decode(body) };
  if (type === RECORD.bots) return { type: "bots", bots: parseBots(text.decode(body)) };
  if (type === RECORD.audio) return { type: "audio", pcm: body };
  if (type === RECORD.chat) return { type: "chat", chat: parseChat(text.decode(body)) };
  if (type === RECORD.looks) return { type: "looks", looks: parseLooks(text.decode(body)) };
  throw new Error(`unknown helper record type ${type}`);
}

// Returns a function to feed with stdout chunks. It throws when the stream is not in the record format.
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

// The first three bytes of every JPEG are "/9j/" in base64. The helper reads the picture itself.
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
  if (v?.t === "talk" && v.on === false) return { t: "talk", on: false };
  if (v?.t === "talk" && v.on === true && v.as === "message" && isJpeg(v.picture)) return { t: "talk", on: true, as: "message", picture: v.picture };
  if (v?.t === "talk" && v.on === true && (v.as === "call" || v.as === "message") && v.picture === undefined) return { t: "talk", on: true, as: v.as };
  if (v?.t === "show" && isJpeg(v.picture)) return { t: "show", picture: v.picture };
  return null;
}
