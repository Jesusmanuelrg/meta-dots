import { randomBytes } from "node:crypto";
import { join } from "node:path";
import { APPS } from "../../shared/protocol.ts";
import { startBridge } from "./bridge.ts";

const port = Number(process.env.PORT ?? 8790);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error(`PORT is not a port number: ${process.env.PORT}`);

const app = process.env.BOT_APP ?? "dot";
if (!APPS.some((known) => known === app)) throw new Error(`BOT_APP is not one of ${APPS.join(", ")}: ${app}`);

const helper = process.env.HELPER ?? join(import.meta.dir, "..", "..", "mac-helper", ".build", "release", "mac-helper");

// Whoever has the key can talk to the bots, so there is always one. ACCESS_KEY pins it across restarts.
const accessKey = process.env.ACCESS_KEY ?? randomBytes(16).toString("hex");

// The wearer's voice is played into this output device. The app listens on its input side.
const voiceDevice = process.env.VOICE_DEVICE ?? "BlackHole 2ch";

function voicePlayer(): string[] | undefined {
  const listing = Bun.spawnSync(
    ["ffmpeg", "-hide_banner", "-f", "lavfi", "-i", "anullsrc", "-t", "0.01", "-f", "audiotoolbox", "-list_devices", "true", "-"],
    { stderr: "pipe", stdout: "ignore" },
  );
  for (const line of listing.stderr.toString().split("\n")) {
    const [, index, name] = line.match(/\[(\d+)\]\s+(.+), \S+$/) ?? [];
    if (!index || name?.trim() !== voiceDevice) continue;
    // Small probe and no input buffering, so speech starts playing with the first chunks.
    return [
      "ffmpeg", "-hide_banner", "-loglevel", "error", "-probesize", "32", "-analyzeduration", "0", "-fflags", "nobuffer",
      "-protocol_whitelist", "pipe", "-f", "webm", "-i", "pipe:0", "-f", "audiotoolbox", "-audio_device_index", index, "-",
    ];
  }
  return undefined;
}

const player = voicePlayer();
console.log(player ? `voice plays into ${voiceDevice}` : `no audio device named ${voiceDevice}, voice is off`);

const bridge = startBridge({ port, helper, accessKey, player, helperEnv: { BOT_APP: app, VOICE_DEVICE: voiceDevice } });
console.log(`bridge on http://localhost:${bridge.port}/?k=${accessKey}, showing ${app}`);

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, async () => {
    await bridge.stop();
    process.exit(0);
  });
}
