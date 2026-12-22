# Meta Dots

Talk to your ChatGPT Dot from Meta Ray-Ban Display glasses. The Dot floats on the display as its own character. You call it, dictate a message and read the answer, or show it what you see.

It also works with the bots of Grok Bot, one app per run.

Neither app has an API for this. A small helper on your Mac watches the app's window, presses the app's own buttons and reads its text through macOS Accessibility. The app keeps running on your Mac, signed in as you.

## Use it

The Neural Band sends swipes and pinches.

- A pinch on the character offers Call, Message or Show. A swipe left or right picks one, a pinch takes it, a swipe down goes back.
- **Call.** You hear the bot in the glasses. A pinch or a swipe down hangs up.
- **Message.** You dictate once the glasses say "Listening". A pinch sends the message and a swipe down drops it. The answer appears as text. Swipe up or down to scroll it, right to see the whole chat, left to go back. A pinch dictates the next message.
- **Show.** The camera opens and you see its picture. A pinch takes the picture and starts a message about it, so you can ask "what is this?". A swipe down closes the camera. During a call, a swipe up opens the camera and a pinch sends the picture into the chat. ChatGPT only.
- With several bots, a swipe left or right shows another one, and a swipe down lists them all.

## Requirements

- macOS 14 or later, with the Swift toolchain
- The ChatGPT app with a Dot, or Grok Bot, open and signed in
- [Bun](https://bun.sh) 1.3 or later
- ffmpeg
- [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole), a virtual microphone
- Meta Ray-Ban Display with Developer Mode, to add a web app by its address. Meta gives such an app the camera and microphone only on software v131 or later and with a [verified developer account](https://wearables.developer.meta.com/docs/develop/webapps/build/camera-and-mic/)
- An HTTPS address that reaches your Mac, for example a Cloudflare Tunnel

## Run it

```bash
bun install
bun run build
ACCESS_KEY=$(openssl rand -hex 16) bun start
```

The bridge prints its address with the key. Point your tunnel at port 8790 and open `https://your-host/?k=<key>` as a web app on the glasses.

macOS asks for two permissions, for the app you start the bridge from. Screen Recording lets the helper see the window and hear the app. Accessibility lets it press buttons and read the chat. The glasses say which one is missing. After you grant one, restart the bridge.

Before you connect, open your Dot's page in ChatGPT and do not minimize the window. For Grok Bot, show its list of bots in the light appearance.

| Variable | Default | Meaning |
| --- | --- | --- |
| `BOT_APP` | `dot` | `dot` for ChatGPT, `grok` for Grok Bot |
| `ACCESS_KEY` | random at each start | At least 16 characters. Whoever has it can talk to your bots. Set it to keep the same address |
| `PORT` | `8790` | Port of the bridge, on this Mac only |
| `VOICE_DEVICE` | `BlackHole 2ch` | Audio device your voice is played into |
| `BOT_CONTROL` | on | `0`: press nothing in the app. You start a voice chat there yourself, and a pinch opens your microphone to it |
| `BOT_KEEP_MIC` | off | `1`: leave the Mac's input device alone |
| `HELPER` | the release build | Helper to run |

To try the page without glasses or permissions, run `bun run dev` and open the printed address in a desktop browser. It uses three made-up bots. The arrow keys are swipes and Enter is a pinch.

## How it works

```
glasses (web page)  <── WebSocket ──>  bridge (Bun)  <── stdio ──>  mac-helper (Swift)
```

- `mac-helper` captures the app's window and its sound with ScreenCaptureKit, and works the app through Accessibility.
- `bridge` serves the page, passes messages along and plays your voice into the virtual microphone with ffmpeg.
- `glasses` draws the character, records the microphone and reads the Neural Band.
- `shared/protocol.ts` is the contract between the three.

**The character.** The helper measures it from the window's picture (`BotLook.swift`): its colour, how far its body reaches in 128 directions, and its two eyes as rounded bars. The glasses get those numbers, and draw the character with WebGL (`glasses/blob.js`) as a fan of 128 triangles lit like a solid. It breathes, blinks and moves with the bot's voice. A Dot that wears something, or is a pet, is not described by those numbers. Then the glasses also get a small picture of it, cut out of the window (`BotSkin.swift`), and lay it over the same body. This repository holds no artwork from either app. The way of describing a character follows [bloub](https://github.com/jeremy-prt/bloub), without its code or shapes.

**Finding it.** ChatGPT's Dot is found through Accessibility, with the name you gave it. If you change its name, colour or shape, the glasses follow by themselves. Grok Bot's list is read from the picture, with macOS Vision for the names (`BotFinder.swift`).

**Your voice.** While glasses are connected, the Mac's input device is the virtual microphone, so the bot hears the glasses and not the room. The helper puts your input device back when it stops. If it crashed, the next start does.

**Your pictures.** A picture goes from the glasses through the bridge to the helper and is never written to a file. ChatGPT takes a pasted picture only while it is the app in front, so the helper brings it forward for about half a second, pastes, and puts back the app you were in and what your clipboard held.

**The right chat.** The helper checks that the open chat is the chosen bot's before it dictates and again before it sends. If it is not, it sends nothing. It leaves alone any call, dictation or draft that it did not start.

The helper runs only while glasses are connected and for ten seconds after, and only one runs per Mac.

**Battery.** The character is drawn 15 to 30 times a second, only while a view shows it, and with no more pixels than the view needs. The camera is on only while you see its picture. The sound clock and the link rest while nothing goes on. Once the character is measured, the helper looks at the window once every ten seconds.

## Security

The access key is the only thing between the internet and your bots. Whoever has the address with the key can call and message them on your account, read the chat, and so ask for anything your Dot can do. Treat it like a password. A restart with another key shuts out the old one. The bridge listens on the Mac itself and expects a tunnel that adds TLS.

## Limits

- A Dot with glasses, headphones, a hat, star eyes or a pet's shape is drawn from a small picture of it, about 120 pixels wide as ChatGPT shows it. It is softer than a plain one, and it blinks only if its eyes are ordinary. This was tried with made-up characters (`bun run dressed`), not with every one ChatGPT offers.
- A picture sent during a call reaches the chat. Whether the bot's voice takes it up at once is not known.
- The camera has not been tried on the glasses yet.
- While glasses are connected, every app that records the Mac's input hears them and not your microphone.
- The helper finds buttons by their English titles and by class names inside the apps. An update of either app can break it.
- ChatGPT describes the Dot's page only while that page is open and its window is not minimized.
- ChatGPT shows no words while it listens. The glasses show what it heard once the dictation has ended.
- A dropped message can leave its draft in the app's message box.
- If you use the app yourself at the same time, you and the glasses change the open chat under each other.
- Grok Bot's characters are measured more finely with its window on a Retina display.
- A newly built helper needs about half a minute before Grok Bot's names appear.

## Checks

```bash
bun run test
bun run typecheck
bun run look
bun run dressed
```

`look` runs the real helper against the open app for a few seconds, lists the bots with what it measured, and writes a picture drawn from those numbers. It presses nothing and leaves your input device alone. `dressed` needs no app: it draws made-up characters, plain and with glasses, headphones or a hat, and checks what the helper takes of each.

## License

MIT. Not affiliated with OpenAI, SpaceXAI or Meta.
