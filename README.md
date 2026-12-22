<h1 align="center"><img src="docs/brand/banner.jpeg" width="100%" alt="Meta Dots for Meta Ray-Ban Display"></h1>

<p align="center">
  <strong>Talk to your ChatGPT Dot, read its replies, or show it what you see.</strong><br>
  Your character floats in the lens. Your Mac runs the conversation.
</p>

<p align="center">
  <a href="#desktop-demo">Try the demo</a> ·
  <a href="#setup">Set up your glasses</a> ·
  <a href="#gestures">Gestures</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="LICENSE">MIT license</a>
</p>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/brand/message.jpeg">
  <img src="docs/brand/demo.gif" width="100%" alt="Desktop demo switching between Ada and Bo, then sending hello to Ada and reading her reply. The panel pairs each keyboard shortcut with its Neural Band gesture.">
</picture>

<p align="center"><sub>Recorded in the desktop demo with simulated bots · <a href="docs/brand/message.jpeg">View still screenshots</a></sub></p>

Meta Dots connects your glasses to **ChatGPT** or **Grok Bot**, one Mac app at a time. A small helper reads the app’s window and operates its controls through macOS Accessibility. You stay signed in on your Mac.

## Desktop demo

With [Bun](https://bun.sh) 1.3 or later, run these commands from the repository root.

```bash
bun install
bun run dev
```

Open the printed URL in a desktop browser. The demo uses three simulated bots and scripted replies. You can try it without glasses or Mac capture permissions. It needs ffmpeg, and BlackHole for calls and messages.

To try the message flow, press <kbd>Enter</kbd> to open Ada’s menu, <kbd>→</kbd> to highlight **Message**, then <kbd>Enter</kbd> to start dictation. Press <kbd>Enter</kbd> again to send “hello”. Use the arrow keys for swipes and Enter for a pinch. A click is a pinch too, and after the first click only clicks count.

## Setup

### What you need

- macOS 14 or later, with the Swift toolchain
- The ChatGPT app with a Dot, or Grok Bot, open and signed in
- [Bun](https://bun.sh) 1.3 or later
- ffmpeg
- [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole), a virtual microphone
- Meta Ray-Ban Display with Developer Mode, to add a web app by its address. Meta gives such an app the camera and microphone only on software v131 or later and with a [verified developer account](https://wearables.developer.meta.com/docs/develop/webapps/build/camera-and-mic/)
- An HTTPS address that reaches your Mac, for example a Cloudflare Tunnel

### Connect your glasses

1. Open your Dot’s page in ChatGPT and keep the window visible. For Grok Bot, open the bot list in light appearance and set `BOT_APP=grok` when starting the bridge.
2. Build the Mac helper and start the bridge.

```bash
bun install
bun run build
ACCESS_KEY=<key> bun start
```

Make the key once with `openssl rand -hex 16` and use the same one each time, so the address on the glasses stays the same.

3. Point your HTTPS tunnel at port `8790`. Use the key printed by the bridge to open `https://your-host/?k=<key>` as a web app on the glasses.
4. Grant **Screen Recording** and **Accessibility** to the app you launched the bridge from. The first lets the helper see and hear the app. The second lets it press buttons and read the chat. Restart the bridge after granting permissions.

> [!WARNING]
> Keep the full URL private. Anyone with the key can read your chat and act through your bots. [How to revoke access](#security)

## Gestures

Pinch the character to open the menu. Swipe left or right to choose an action, then pinch to confirm.

| Action | Neural Band controls |
| --- | --- |
| **Call** | Listen through the glasses. Pinch or swipe down to hang up. |
| **Message** | Speak when you see “Listening”. Pinch to send or swipe down to discard. Pinch again after the reply to dictate another message. |
| **Read** | Swipe up or down to scroll a reply. Swipe right for the full conversation and left to return. |
| **Show** · ChatGPT only | Pinch to take a photo and start a question about it. Swipe down to close the camera. During a call, swipe up to open the camera and pinch to send the photo. |
| **Switch bots** | From the character view, swipe left or right to switch bots or down to list them all. |

> [!NOTE]
> Camera support hasn’t been tested on the glasses yet. See [known limits](#limits).

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `BOT_APP` | `dot` | `dot` for ChatGPT, `grok` for Grok Bot |
| `ACCESS_KEY` | random at each start | At least 16 characters. Whoever has it can talk to your bots |
| `PORT` | `8790` | Port of the bridge, on this Mac only |
| `VOICE_DEVICE` | `BlackHole 2ch` | Audio device your voice is played into |
| `BOT_CONTROL` | on | `0`: press nothing in the app. You start a voice chat there yourself, and a pinch opens your microphone to it |
| `BOT_KEEP_MIC` | off | `1`: leave the Mac's input device alone |
| `HELPER` | the release build | Helper to run |

## How it works

```
glasses (web page)  <── WebSocket ──>  bridge (Bun)  <── stdio ──>  mac-helper (Swift)
```

- `mac-helper` captures the app's window and its sound with ScreenCaptureKit (`WindowCapture.swift`), reads the app's page through Accessibility (`AppPage.swift`) and presses its buttons (`Conversation.swift`). What differs between the two apps is in `KnownApp.swift`.
- `bridge` serves the page, passes messages along and plays your voice into the virtual microphone with ffmpeg.
- `glasses` draws the character, records the microphone and reads the Neural Band.
- `shared/protocol.ts` is the contract between the three.

**The character.** The helper measures it from the window's picture (`PlainCharacter.swift`): its colour, how far its body reaches in 128 directions, and its two eyes as rounded bars. The glasses get those numbers, and draw the character with WebGL (`glasses/blob.js`) as a fan of 128 triangles lit like a solid. It breathes, blinks and moves with the bot's voice. A Dot that wears something, or is a pet, is not described by those numbers. Then the glasses also get a small picture of it, cut out of the window (`DressedCharacter.swift`), and lay it over the same body. This repository holds no artwork from either app. The way of describing a character follows [bloub](https://github.com/jeremy-prt/bloub), without its code or shapes.

**Finding it.** ChatGPT's Dot is found through Accessibility, with the name you gave it. If you change its name, colour or shape, the glasses follow by themselves. Grok Bot's list is read from the picture, with macOS Vision for the names (`BotFinder.swift`).

**Your voice.** While glasses are connected, the Mac's input device is the virtual microphone, so the bot hears the glasses and not the room. The helper puts your input device back when it stops. If it crashed, the next start does.

**Your pictures.** A picture goes from the glasses through the bridge to the helper and is never written to a file. ChatGPT takes a pasted picture only while it is the app in front, so the helper brings it forward for about half a second, pastes, and puts back the app you were in and what your clipboard held.

**The right chat.** The helper checks that the open chat is the chosen bot's before it dictates and again before it sends. If it is not, it sends nothing. It leaves alone any call, dictation or draft that it did not start.

The helper runs only while glasses are connected and for ten seconds after, and only one runs per macOS user.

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

## License and credits

[MIT](LICENSE) © 2026 Jesusmanuelrg. Independent project, unaffiliated with OpenAI, SpaceXAI or Meta.

The [orange icon](docs/brand/icon.png) takes its shape from Ada in the demo. The banner uses cropped and repositioned details from [*Earthrise*](https://commons.wikimedia.org/wiki/File:NASA-Apollo8-Dec24-Earthrise.jpg), photographed by William Anders on Apollo 8 (NASA, 1968). The animated guide pairs captures from `bun run dev` with an illustrated control panel.
