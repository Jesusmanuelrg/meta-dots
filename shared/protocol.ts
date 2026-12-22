export const APPS = ["dot", "grok"] as const;

export type HelperStatus = { needs: "Screen Recording" | "Accessibility" | null };

export type Bots = {
  app: string; // the app's name, or "" while its window is not found
  names: string[]; // every bot seen since the helper started, in the order first seen, so an index keeps its meaning
  picked: number; // index of the bot the wearer picked, the one a call or a message goes to. -1 when there is none
  working: boolean[]; // per bot: the app says it is working
  calling: boolean; // a voice chat is open in the app
  canCall: boolean; // the app can be read and a call or a message can start
  canShow: boolean; // and send a picture of what the wearer sees
  handsOff: boolean; // BOT_CONTROL=0: the helper presses nothing, and the glasses only lend their microphone
};

// One character. Lengths are in halves of the square it sits in, from the body's middle, x to the right and y
// downwards. Angles are in radians, clockwise from pointing right.
export type BotLook = {
  name: string;
  color: string; // #rrggbb
  outline: number[]; // how far the body reaches in each of LOOK.angles directions, evenly spaced, the first pointing right
  eyes: { x: number; y: number; length: number; width: number; angle: number }[]; // at most two, the left one first. `angle` is of the long side
  darkEyes: boolean;
  // The square as PNG in base64, for a character that the numbers above do not describe: with glasses, a hat, a pattern,
  // other eyes, or a pet. Its alpha is the character's shape. `eyes` is then empty unless they are two that can blink.
  skin?: string;
};
export const LOOK = { angles: 128, maxSkinBase64: 400_000 };

// A talk is one stretch of the wearer speaking. The glasses record it as one WebM/Opus stream and send it in chunks,
// as binary WebSocket messages, between talk on and talk off.
//   call: the chat of the picked bot is opened, then its voice chat. The end of the talk hangs up.
//   message: the app's own dictation is started in that chat and hears the talk. The end of the talk sends what it
//   wrote, and the bot's answer is read from the chat and goes to the glasses as text.
//
// A picture from the glasses' camera is a JPEG in base64.
export type TalkKind = "call" | "message";
export const TALK = { mimeType: "audio/webm;codecs=opus", bitsPerSecond: 24_000, chunkMs: 60, maxChunkBytes: 64_000 };
export const PICTURE = { longSide: 1280, quality: 0.8, maxBase64: 2_000_000 };

// idle -> opening (message.start) -> listening (the app hears the wearer) -> sending (message.send) -> waiting (sent)
// <-> replied (the bot has stopped writing, which it can take up again). A picture in a call starts at sending.
// Any state -> failed when a step fails, also when a call does not open. Then `reply` says why, in words for the wearer.
// Any state -> idle on message.cancel, and when a call starts.
export const CHAT_STATES = ["idle", "opening", "listening", "sending", "waiting", "replied", "failed"] as const;
export type Chat = {
  state: (typeof CHAT_STATES)[number];
  bot: string;
  heard: string; // the message as the app has written it so far
  reply: string; // the bot's answer so far, as plain text
  thread: ChatLine[]; // oldest first
};
// me: the wearer wrote it. note: the app's own line, such as a routine it ran.
type ChatLine = { from: "me" | "bot" | "note"; text: string };

// Glasses to bridge, JSON. Binary messages are chunks of the talk. The glasses number their talks.
export type ClientMsg =
  | { t: "hello" }
  | { t: "pick"; bot: string }
  | { t: "talk"; on: true; id: number; as: "call" }
  | { t: "talk"; on: true; id: number; as: "message"; picture?: string }
  | { t: "talk"; on: false; id: number }
  | { t: "show"; picture: string } // to the bot of the open call
  | { t: "cancel" } // drop the message being dictated or answered
  | { t: "ping" };

// Bridge to glasses, JSON. Binary messages are what the app plays: PCM in the APP_AUDIO format.
export type ServerMsg =
  | ({ t: "status" } & HelperStatus)
  | { t: "notice"; text: string }
  | { t: "talk"; on: boolean; id: number } // on: the Mac is playing this client's voice. off: it stopped, for any reason
  | ({ t: "bots" } & Bots)
  | { t: "looks"; looks: BotLook[] } // every character known so far
  | ({ t: "chat" } & Chat)
  | { t: "pong" };

// Signed 16 bit little endian, mono. Silence is left out. The glasses schedule each chunk right after the previous
// one, the first leadMs from now.
export const APP_AUDIO = { sampleRate: 24_000, leadMs: 80 };

// Helper stdout, a stream of records, little endian: u32 bodyLength | u8 type | body.
// status, bots, chat and looks are UTF-8 JSON, sent after every change. log is UTF-8 text. audio is APP_AUDIO.
export const RECORD = { status: 1, log: 2, bots: 3, audio: 4, chat: 5, looks: 6 } as const;

// Helper stdin, one JSON object per line.
export type BotAction = "call.start" | "call.end" | "message.start" | "message.send" | "message.cancel";
export type PictureAction = "call.show" | "message.show";
export type HelperCommand = { pick: string } | { act: BotAction } | { act: PictureAction; picture: string };

// Only one helper captures per Mac user. A helper started while another one runs writes a log record and exits with
// this code before it touches ScreenCaptureKit.
export const HELPER_EXIT_BUSY = 75;
