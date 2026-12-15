# OpenDive

An open-source, Skydive-style computer-use agent for macOS. You give it a task
(⌥⌘Space), it looks at the screen, and it drives the mouse and keyboard like a
person, with a visible companion pointer, a status pill and a caption bubble.

```
screenshot ──▶ Gemini Live (gemini-4-live) ──▶ computer(commands)
     ▲                                              │
     └── results + new screenshot ◀── run lines in order (first failure skips the rest)
```

## Commands (one per line, 0–1000 grid over the screenshot)

The grammar follows ChatGPT Skydive's line DSL, plus a few conveniences (`open`, `url`, `click X,Y`):

```
open APP · url ADDRESS
move X,Y [fast|balanced|deliberate|PTS/S] · move +DX,-DY · moveX,Y
click [left|right|middle] [N] · click X,Y [BUTTON] [N] · doubleclick X,Y · rightclick X,Y
drag X1,Y1 X2,Y2 · hold KEY|left|right|middle · release
scroll X,Y up|down|left|right [N] · scroll DY[,DX] · scrollDY
type TEXT · press cmd+l [N] · wait MS · sleepMS · display ID
confirm MS X,Y TEXT                      review before a risky step (Cancel / Now / Esc)
rect|line|arrow X1,Y1 X2,Y2 [COLOR] [id NAME] · circle CX,CY,R · label X,Y [COLOR] : TEXT · clear [NAME]
say TEXT · done TEXT
```

## Skydive behaviors implemented

| Skydive | OpenDive |
|---|---|
| Line commands run as they arrive; first failure skips the rest | ✓ and every held key/button is released |
| hold / release, held modifiers apply to later input | ✓ `Held:` is reported every turn |
| Speed presets, log-distance motion timing | ✓ fast / balanced / deliberate / points per second |
| Context header (date, time, monotonic time, held input, confirmed commands) | ✓ sent with every screenshot |
| Large view follows the pointer across displays | ✓ plus `display ID` to switch |
| `confirm MS X,Y` review | ✓ countdown pill with Cancel / Now, Esc cancels |
| Ink (rect, circle, line, arrow, label) visible only to the user | ✓ overlay excluded from screenshots |
| User input interrupts; Esc twice stops | ✓ |
| Launcher steering while a task runs | ✓ type in the bar (⌥⌘Space) or `opendive://steer?text=` |
| WebRTC video stream, OpenAI realtime backend | ✗ screenshots per turn over Gemini Live |
| Tasks/notes/permanent memory, remote desktop, helper agent | ✗ not yet |

## Build and run

```bash
scripts/build.sh --run
```

- Signs with your Apple Development identity so the Accessibility and Screen Recording
  grants survive rebuilds (ad-hoc signatures invalidate them every build).
- API key: `GEMINI_API_KEY` in the environment, or a `.env` next to the project
  (`GEMINI_API_KEY=…`, or `OPENDIVE_CREDENTIALS_FILE=/path/to/.env`).
- Logs and every screenshot the model saw: `~/Library/Logs/OpenDive/<time>/`.

Scripting / testing:

```bash
open "opendive://run?task=Open%20play2048.co%20and%20play"   # agent task
open "opendive://exec?lines=open%20Google%20Chrome"          # run lines, no model
open "opendive://stop"
```

Stop a task: the ■ in the pill, Esc twice, or the menu bar icon.

## Layout

| Path | What |
|---|---|
| `Sources/DiveKit/Commands` | Line DSL, parser, streaming line buffer |
| `Sources/DiveKit/Input` | CGEvent driver (main actor), key map, app launcher |
| `Sources/DiveKit/Screen` | ScreenCaptureKit frames, 0–1000 mapping, no-effect detection |
| `Sources/DiveKit/Model` | Gemini Live client, credentials |
| `Sources/DiveKit/Agent` | Executor (Skydive semantics), agent loop, task log |
| `Sources/OpenDive` | Menu bar app, companion overlay, command bar, URL scheme |

## Things we learned the hard way (gemini-4-live)

- Only `AUDIO` output is accepted; act through a function and read `outputAudioTranscription`.
- **Do not send screenshots as `realtimeInput.video`** — the model does not see them and
  invents what is on screen. Send them as `clientContent` `inlineData`.
- An image sent before a `toolResponse` is ignored. Answer the call with
  `scheduling: SILENT`, then send the image + results as a new turn.
- Tell the model when its actions changed nothing (frame diff around the focus point);
  otherwise it repeats dead moves and hallucinates progress.
- Text Input Source APIs hang off the main thread; keep the input driver on the main actor.

## Credits

Key table adapted from [open-computer-use](https://github.com/iFurySt/open-computer-use) (MIT).
Design informed by ChatGPT's Skydive, trycua/cua, simular-ai/Agent-S, vercel-labs/agent-desktop
and google-gemini/computer-use-preview. See THIRD_PARTY_NOTICES.md.

## Voice (Skydive's main mode)

Click the mic in the composer (or `open -g opendive://voice`) to start a voice conversation with
gemini-4-live: microphone audio streams up as 16 kHz PCM, the model's voice plays back at 24 kHz, and
the pill reads **Listening** between requests. While the model talks, the mic is gated to silence so it
never hears itself.

- **Direct voice control** — an utterance made only of direction words (`left left up`, `左 左 上`)
  presses the arrow keys the instant Live transcribes each word, with no model round trip. Anything
  else goes to the model.
- **Speed** — the model is told not to narrate between steps; after actions the screen is sampled
  until it stops changing (≤ `settle`, default 1 s) instead of a fixed pause; end-of-speech detection
  uses a 350 ms silence.
- A/B knobs: `defaults write io.opendive.agent thinkingBudget -int 0`, `mediaResolution MEDIUM`,
  `settle -float 0.6`, `silenceMs -int 350`, `voiceProcessing -bool YES` (system echo cancellation;
  silent on some Macs).
