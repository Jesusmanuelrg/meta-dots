// Contract between the three parts: mac-helper (Swift), bridge (Bun), glasses (web page).

// The two apps the helper knows. dot: the Dot of the ChatGPT app. grok: the bots of Grok Bot. One run shows one app.
export const APPS = ["dot", "grok"] as const;

// The macOS permission the helper lacks, or null when it has what it needs.
export type HelperStatus = { needs: "Screen Recording" | "Accessibility" | null };

// The helper watches the window of a desktop app that shows the wearer's bots as characters and has no API. It tells
// the glasses which bots there are and what each character looks like: its colour, its outline and its eyes, measured
// from the window's picture. A character that wears something comes with a small picture of itself, cut out of the
// window's. The glasses draw and animate the characters themselves. Nothing is taken from the app's files.
export type Bots = {
  app: string; // the app's name, or "" while its window is not found
  names: string[]; // every bot seen since the helper started, in the order first seen, so an index keeps its meaning
  picked: number; // index of the bot the wearer picked, the one a call or a message goes to. -1 when there is none
  working: boolean[]; // per bot: the app says it is working. All false with BOT_CONTROL=0
  calling: boolean; // a voice chat is open in the app
  canCall: boolean; // the glasses can call and message. False: the wearer's voice only reaches a voice chat opened by hand
  canShow: boolean; // and send a picture of what the wearer sees
};

// One character. Lengths are in halves of the square it sits in, from the body's middle, x to the right and y
// downwards. Angles are in radians, clockwise from pointing right.
// The way of describing a character, an outline by direction and eyes as rounded bars, follows github.com/jeremy-prt/bloub.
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
// as binary WebSocket messages, between talk on and talk off. The Mac plays it into the virtual microphone.
//   call: the chat of the picked bot is opened, then its voice chat. The end of the talk hangs up.
//   message: the app's own dictation is started in that chat and hears the talk. The end of the talk sends what it
//   wrote, and the bot's answer is read from the chat and goes to the glasses as text.
// The helper presses the app's own buttons and reads its text through Accessibility, without bringing the app forward.
// A voice chat, a dictation or a draft that the helper did not start is left alone.
//
// A picture from the glasses' camera is a JPEG in base64. It opens a message, whose talk is then about it, or goes to
// the bot of the open call as a message of its own. It is never written to a file.
export type TalkKind = "call" | "message";
export const TALK = { mimeType: "audio/webm;codecs=opus", bitsPerSecond: 24_000, chunkMs: 60, maxChunkBytes: 64_000 };
export const PICTURE = { longSide: 1280, quality: 0.8, maxBase64: 2_000_000 };

// idle -> opening (message.start) -> listening (the app hears the wearer) -> sending (message.send) -> waiting (sent) -> replied (the bot has stopped writing).
// A picture in a call starts at sending. Any state -> failed when a step fails, also when a call does not open. Then
// `reply` says why, in words for the wearer.
// Any state -> idle on message.cancel.
export const CHAT_STATES = ["idle", "opening", "listening", "sending", "waiting", "replied", "failed"] as const;
export type Chat = {
  state: (typeof CHAT_STATES)[number];
  bot: string; // the bot the message is for
  heard: string; // the message as the app has written it so far
  reply: string; // the bot's answer so far, as plain text
  thread: ChatLine[]; // the chat with that bot as the app draws it now, oldest first. Empty while its chat is not open
};
// me: the wearer wrote it. note: the app's own line, such as a routine it ran.
export type ChatLine = { from: "me" | "bot" | "note"; text: string };

// Glasses to bridge, JSON. Binary messages are chunks of the talk.
export type ClientMsg =
  | { t: "hello" }
  | { t: "pick"; bot: string } // the bot the wearer chose, by name
  | { t: "talk"; on: true; as: TalkKind; picture?: string } // the picture only with a message
  | { t: "show"; picture: string } // to the bot of the open call
  | { t: "talk"; on: false }
  | { t: "cancel" } // drop the message being dictated or answered
  | { t: "ping" };

// Bridge to glasses, JSON. Binary messages are what the app plays: PCM in the APP_AUDIO format.
export type ServerMsg =
  | ({ t: "status" } & HelperStatus)
  | { t: "notice"; text: string }
  | { t: "talk"; on: boolean } // on: the Mac is playing this client's voice. off: it stopped, for any reason
  | ({ t: "bots" } & Bots) // on every change
  | { t: "looks"; looks: BotLook[] } // every character known so far, on every change
  | ({ t: "chat" } & Chat) // on every change
  | { t: "pong" };

// Signed 16 bit little endian, mono. Silence is left out. The glasses schedule each chunk right after the previous
// one, the first leadMs from now.
export const APP_AUDIO = { sampleRate: 24_000, leadMs: 80 };

// Helper stdout, a stream of records, little endian: u32 bodyLength | u8 type | body.
// status, bots, chat and looks are UTF-8 JSON, sent after every change. log is UTF-8 text. audio is APP_AUDIO.
export const RECORD = { status: 1, log: 2, bots: 3, audio: 4, chat: 5, looks: 6 } as const;

// Helper stdin, one JSON object per line.
export type BotAction = "call.start" | "call.end" | "message.start" | "message.send" | "message.cancel";
export type PictureAction = "call.show" | "message.show"; // message.show: message.start with a picture
export type HelperCommand = { pick: string } | { act: BotAction } | { act: PictureAction; picture: string };

// Only one helper captures per Mac user. A helper started while another one runs writes a log record and exits with
// this code before it touches ScreenCaptureKit.
export const HELPER_EXIT_BUSY = 75;
