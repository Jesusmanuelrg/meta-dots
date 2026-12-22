// Stands in for mac-helper: the same stdio format, with three made-up bots. Picking one plays a moment of silence.
// FAKE_BUSY=1 behaves like a helper that finds another one capturing: one log record, then exit with HELPER_EXIT_BUSY.
import { HELPER_EXIT_BUSY, LOOK, RECORD, type BotAction, type PictureAction, type BotLook, type Bots, type Chat, type HelperCommand } from "../../shared/protocol.ts";

const out = Bun.stdout.writer();
function emit(type: keyof typeof RECORD, body: Uint8Array | string | object) {
  const bytes = body instanceof Uint8Array ? body : Buffer.from(typeof body === "string" ? body : JSON.stringify(body));
  const head = Buffer.alloc(5);
  head.writeUInt32LE(bytes.length, 0);
  head.writeUInt8(RECORD[type], 4);
  out.write(head);
  out.write(bytes);
  out.flush();
}

if (process.env.FAKE_BUSY === "1") {
  emit("log", "another mac-helper is already capturing this Mac. This one exits.");
  process.exit(HELPER_EXIT_BUSY);
}

const bots: Bots = { app: "Fake Bots", names: ["Ada", "Bo", "Cy"], picked: 0, working: [false, true, false], calling: false, canCall: true, canShow: true };

// A made-up character: a body of `lobes` bumps around a disc, and two upright eyes.
function look(name: string, color: string, lobes: number): BotLook {
  const outline = Array.from({ length: LOOK.angles }, (_, step) => 0.72 + 0.1 * Math.cos((lobes * 2 * Math.PI * step) / LOOK.angles));
  const eye = (x: number) => ({ x, y: -0.12, length: 0.24, width: 0.1, angle: Math.PI / 2 });
  return { name, color, outline, eyes: [eye(-0.16), eye(0.16)], darkEyes: false };
}

emit("status", { needs: null });
emit("bots", bots);
emit("looks", [look("Ada", "#e8442e", 5), look("Bo", "#3b6cf6", 3), look("Cy", "#111111", 0)]);

// The fake app hears "hello" and answers with the bot's name.
function act(action: BotAction | PictureAction) {
  const name = bots.names[bots.picked]!;
  const heard: Chat["thread"] = [{ from: "me", text: "hello" }];
  const say = (chat: Chat) => emit("chat", chat);
  if (action === "call.start" || action === "call.end") {
    bots.calling = action === "call.start";
    emit("bots", bots);
  } else if (action === "call.show") {
    say({ state: "replied", bot: name, heard: "a picture", reply: `${name} sees it`, thread: [] });
  } else if (action === "message.start" || action === "message.show") {
    say({ state: "opening", bot: name, heard: "", reply: "", thread: [] });
    say({ state: "listening", bot: name, heard: "hello", reply: "", thread: [] });
  } else if (action === "message.send") {
    say({ state: "waiting", bot: name, heard: "hello", reply: "", thread: heard });
    say({ state: "replied", bot: name, heard: "hello", reply: `${name} here`, thread: [...heard, { from: "bot", text: `${name} here` }] });
  } else {
    say({ state: "idle", bot: name, heard: "", reply: "", thread: [] });
  }
}

for await (const line of console) {
  if (!line) continue; // Bun ends the input with an empty line
  const command: HelperCommand = JSON.parse(line);
  if ("act" in command) {
    act(command.act);
  } else if (bots.names.includes(command.pick)) {
    bots.picked = bots.names.indexOf(command.pick);
    emit("bots", bots);
    emit("audio", Buffer.alloc(480));
  }
}
process.exit(0); // stdin closed: the bridge is gone
