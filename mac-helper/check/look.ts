// Runs the helper against the real app for a few seconds: lists the bots it finds and what it took of
// each one's look, and writes the looks side by side as one picture. It leaves the Mac's input device alone and presses nothing.
// Usage: bun run look [directory for the picture]   (after `bun run build`, with the app open. BOT_APP=grok for Grok Bot)
import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { createRecordParser } from "../../bridge/src/parse.ts";
import { LOOK, type BotLook, type Bots } from "../../shared/protocol.ts";

const out = process.argv[2] ?? join(import.meta.dir, "out");
mkdirSync(out, { recursive: true });
const helper = Bun.spawn([join(import.meta.dir, "..", ".build/release/mac-helper")], {
  stdin: "pipe",
  stdout: "pipe",
  stderr: "ignore",
  env: { ...process.env, BOT_CONTROL: "0", BOT_KEEP_MIC: "1" },
});

let bots: Bots | null = null;
let looks: BotLook[] = [];
const feed = createRecordParser((record) => {
  if (record.type === "bots") bots = record.bots;
  else if (record.type === "looks") looks = record.looks;
  else if (record.type === "status" && record.status.needs) console.log(`needs ${record.status.needs}`);
  else if (record.type === "log") console.log(`helper: ${record.text}`);
});
void (async () => {
  for await (const chunk of helper.stdout) feed(chunk);
})();

// The first text recognition by a newly built helper takes about half a minute. Then the looks get a few passes to settle.
const until = performance.now() + 90_000;
while (!(bots as Bots | null)?.names.length && performance.now() < until) await Bun.sleep(100);
await Bun.sleep(6000);
helper.stdin.end();
await helper.exited;

const found = bots as Bots | null;
if (!found?.names.length) {
  console.error("no bots found in the window");
  process.exit(1);
}
// Each look drawn from its numbers into a square: body in grey, eyes in white.
const side = 160;
const sheet = Buffer.alloc(side * side * looks.length);
for (const [at, look] of looks.entries()) {
  console.log(`${look.name}: ${look.color}, reaches ${Math.min(...look.outline).toFixed(2)} to ${Math.max(...look.outline).toFixed(2)} of its square, ${look.eyes.length} eyes${look.skin ? ", with a skin" : ""}`);
  for (let row = 0; row < side; row++) {
    for (let column = 0; column < side; column++) {
      const x = ((column + 0.5) / side) * 2 - 1;
      const y = ((row + 0.5) / side) * 2 - 1;
      const turn = ((Math.atan2(y, x) / (2 * Math.PI) + 1) % 1) * LOOK.angles;
      const reach = look.outline[Math.floor(turn)]! + (look.outline[(Math.floor(turn) + 1) % LOOK.angles]! - look.outline[Math.floor(turn)]!) * (turn % 1);
      const inEye = look.eyes.some((eye) => {
        const along = (x - eye.x) * Math.cos(eye.angle) + (y - eye.y) * Math.sin(eye.angle);
        const across = -(x - eye.x) * Math.sin(eye.angle) + (y - eye.y) * Math.cos(eye.angle);
        return Math.hypot(Math.max(Math.abs(along) - (eye.length - eye.width) / 2, 0), across) < eye.width / 2;
      });
      sheet[row * side * looks.length + at * side + column] = inEye ? 255 : Math.hypot(x, y) < reach ? 150 : 0;
    }
  }
}
const file = join(out, "looks.pgm");
await Bun.write(file, Buffer.concat([Buffer.from(`P5\n${side * looks.length} ${side}\n255\n`), sheet]));
console.log(`${found.app}: ${found.names.length} bots, ${looks.length} looks, drawn side by side in ${file}`);
const missing = found.names.filter((name) => !looks.some((look) => look.name === name));
if (missing.length) {
  console.error(`no look for: ${missing.join(", ")}`);
  process.exit(1);
}
console.log("ok");
