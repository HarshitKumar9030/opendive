<div align="center">

<img src="Resources/OpenDiveIcon.png" width="128" alt="OpenDive icon">

# OpenDive

**A voice-first AI agent that sees your Mac's screen and drives it for you.**

Talk to it or type a task. It looks at the screen, moves the mouse, clicks and types like a
person, and shows what it is doing with an on-screen companion, a status pill and captions.

![Platform](https://img.shields.io/badge/macOS-14%2B-111827)
![Swift](https://img.shields.io/badge/Swift-6-F05138)
![Model](https://img.shields.io/badge/model-Gemini%20Live-4285F4)
![License](https://img.shields.io/badge/license-MIT-22C55E)
![Status](https://img.shields.io/badge/status-prototype-F59E0B)

**English** · [简体中文](./README.zh-CN.md)

</div>

---

OpenDive is an independent, open-source take on the "AI that uses your computer" idea
popularized by OpenAI's Skydive, built natively for macOS on Google's Gemini Live.
It is a prototype: it works end to end on a real Mac, and it can also make mistakes on your
real desktop. Watch it while it works.

## What it does

- **Voice conversation.** Click the mic and talk. OpenDive streams your microphone to Gemini Live,
  replies with a short caption on screen, and acts when you ask it to do something ("open Chrome and search for flights
  to Tokyo", "turn on dark mode", "what does this error mean?"). The session stays open between
  requests, and you can talk over it or redirect it at any time. Spoken replies are off by
  default (they add nothing but delay); turn them on with `voiceReplies`.
- **Typed tasks.** ⌥⌘Space opens the composer. Type a task; while it runs, anything you type
  steers it ("use the other window").
- **A visible companion.** A small glass tile with the OpenDive arrow sits on the agent's pointer,
  with a status pill (Connecting…, Working, Listening, Completed) and a black caption for what
  the model says.
- **You stay in control.** Moving the mouse or typing pauses the agent's next action; pressing
  Esc twice, ⌘⇧., the ■ in the pill or the × stops it. Risky steps can be shown as a countdown you
  can cancel (`confirm`).

## Requirements

- macOS 14 or later, Xcode 16 / Swift 6 toolchain
- A [Gemini API key](https://aistudio.google.com/apikey) with access to a Gemini Live model
  (default `gemini-4-live`; change with `defaults write io.opendive.agent model <name>`)
- Permissions you grant in System Settings › Privacy & Security: **Accessibility** (input),
  **Screen Recording** (screenshots), **Microphone** (voice mode)

## Quick start

```bash
git clone https://github.com/zicojiao/opendive.git
cd opendive
cp .env.example .env        # then put your key in it
scripts/build.sh --run
```

`scripts/build.sh` signs the app with your Apple Development identity if you have one. macOS
ties the Accessibility and Screen Recording grants to the signature; with ad-hoc signing
(no identity) you have to grant them again after every rebuild. Override with
`OPENDIVE_SIGN_IDENTITY` and `OPENDIVE_BUNDLE_ID`.

The key is read from `GEMINI_API_KEY` / `GOOGLE_API_KEY` in the environment, or from a `.env`
next to the project. It is never logged.

## How it works

```mermaid
flowchart LR
    Mic["Microphone"] -->|16 kHz PCM| Live
    Screen["ScreenCaptureKit screenshot"] -->|JPEG + context| Live["Gemini Live<br/>WebSocket"]
    Live -->|"computer(commands)"| Exec["Executor<br/>line by line"]
    Live -->|captions| UI["Companion, pill, caption"]
    Exec --> Input["CGEvent input"]
    Exec -->|results + new screenshot| Live
```

The model acts through a single tool, `computer(commands)`, whose argument is a few lines of a
small command language. Lines run in order; the first failure skips the rest of the batch and
releases anything held. After each batch OpenDive waits until the screen stops changing, takes a
new screenshot and sends it back with the results and a context header (time, held input, recent
commands, displays).

Voice and typed tasks use the same desktop controls. Speech transcripts never trigger local
keystrokes. The model can request a key press through the tool when the instruction and screen
context call for it.

For DiveKit clients, the former `DirectVoice` and `Agent.directionKeys` shortcuts have been removed.
Use `Agent.startVoice()` for a voice session or `Agent.onHeard` to observe transcripts.

### Command language

Coordinates are on a 0–1000 grid over the screenshot.

```
open APP · url ADDRESS
move X,Y [fast|balanced|deliberate|PTS/S] · move +DX,-DY
click [left|right|middle] [N] · click X,Y [BUTTON] [N] · doubleclick X,Y · rightclick X,Y
drag X1,Y1 X2,Y2 · hold KEY|left|right|middle · release
scroll X,Y up|down|left|right [N] · scroll DY[,DX]
type TEXT · press cmd+l [N] · wait MS · display ID
confirm MS X,Y TEXT                      countdown the user can cancel before a risky step
rect|line|arrow X1,Y1 X2,Y2 [COLOR] [id NAME] · circle CX,CY,R · label X,Y [COLOR] : TEXT · clear [NAME]
say TEXT · done TEXT
```

Drawings (`rect`, `arrow`, `label`, …) are shown only to you and never appear in the model's
screenshots.

## Privacy: what leaves your Mac

- **To Gemini Live (Google):** a screenshot of the display under the pointer at the start of a
  task and after every batch of commands, the text of your task, and, in voice mode, your
  microphone audio.
- **Stays on your Mac:** the task logs in `~/Library/Logs/OpenDive/`. By default they hold only timings, command verbs and
  errors, with no screenshots or text. `defaults write io.opendive.agent logLevel debug` also keeps
  every screenshot the model saw and the full text (useful for debugging); `off` writes nothing.

Move private windows out of view before starting a task.

## Configuration

| Setting | Default | |
|---|---|---|
| `defaults write io.opendive.agent model NAME` | `gemini-4-live` | Live model |
| `… settle -float S` | `1.0` | Max wait for the screen to settle after actions |
| `… silenceMs -int MS` | `350` | Silence that ends your spoken turn |
| `… mediaResolution LOW\|MEDIUM\|HIGH` | `HIGH` | Screenshot detail sent to the model |
| `… logLevel off\|metrics\|debug` | `metrics` | What task logs keep |
| `… voiceReplies -bool YES` | off | Also speak replies aloud (the mic is muted while it talks) |
| `… voiceProcessing -bool YES` | off | System echo cancellation (silent on some Macs) |

Scripting and tests use the `opendive://` URL scheme. Because any web page or app can open these
URLs, by default they can only show the composer (`run` fills in the task; you still press Return)
or stop a task. To allow the routes below, opt in on your own Mac:

```bash
defaults write io.opendive.agent allowURLControl -bool YES
open -g "opendive://run?task=Open%20Chrome%20and%20search%20for%20weather"   # agent task
open -g "opendive://exec?lines=open%20Google%20Chrome"          # run lines, no model
open -g "opendive://voice"                                       # start a voice session
open -g "opendive://stop"
```

## Project layout

| Path | What |
|---|---|
| `Sources/DiveKit/Commands` | Command language and parser |
| `Sources/DiveKit/Input` | CGEvent input driver, key map, app launcher |
| `Sources/DiveKit/Screen` | ScreenCaptureKit capture, grid mapping, change detection |
| `Sources/DiveKit/Model` | Gemini Live client, credentials |
| `Sources/DiveKit/Audio` | Two-way voice |
| `Sources/DiveKit/Agent` | Agent loop, executor, task log |
| `Sources/OpenDive` | The app: composer, companion, captions, drawings, menus, URL scheme |

## Lessons learned with Gemini Live

- The Live model only answers in audio. Act through a function call and read the spoken words
  from the output transcription.
- Screenshots sent as `realtimeInput.video` were effectively invisible to the model; send them as
  `clientContent` inline images.
- An image sent before a `toolResponse` is ignored. Answer the call with `scheduling: SILENT`, then
  send the new screenshot and results as a fresh turn.
- Tell the model when its actions changed nothing (frame diff around the last action), or it
  repeats dead moves and reports progress that did not happen.
- Speech before a tool call delays the action by seconds. Asking the model not to narrate between
  steps brought the median step from 2–6 s down to about 1.8 s.

## Limitations

- One screenshot per step (no continuous video), so fast-changing screens can be missed.
- Keys and clicks go to whatever app is in front.
- Hiding the system cursor while the agent works uses a private CoreGraphics call.

## Contributing

Issues and pull requests are welcome. Please run `swift test` before sending a change, and never
commit API keys or `.env` files.

## Credits

Key table adapted from [open-computer-use](https://github.com/iFurySt/open-computer-use) (MIT).
Ideas from OpenAI's Skydive, [trycua/cua](https://github.com/trycua/cua),
[simular-ai/Agent-S](https://github.com/simular-ai/Agent-S) and
[google-gemini/computer-use-preview](https://github.com/google-gemini/computer-use-preview).
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

OpenDive is not affiliated with or endorsed by OpenAI or Google.

## License

[MIT](LICENSE)
