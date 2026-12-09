<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="sawt app icon">
</p>

<h1 align="center">sawt</h1>

<p align="center">
  Live dictation for macOS that reads your screen to spell names right.<br>
  <em>sawt</em> (صوت) is Arabic for "voice".
</p>

<p align="center">
  <a href="https://github.com/angelol/sawt/actions/workflows/ci.yml"><img src="https://github.com/angelol/sawt/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey" alt="macOS 14+">
  <img src="https://img.shields.io/badge/swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="Apache-2.0 license"></a>
</p>

Hold the right Command key in any app and speak. sawt types what you say into the text field you're in, live, while you're still talking. Release the key to finish.

Speech recognition gets everyday words right and stumbles over the words that matter most: colleagues' names, product names, ticket numbers, the jargon of a codebase. Those words are usually already on your screen. When you start dictating, sawt reads the text in the window you're typing into and gives it to the speech model as context. In a test with a Slack channel on screen, transcription without context produced "A dies entomage" and "Zedital"; with the screen as context it wrote "Adaeze and Tomasz" and "Zitadel".

## How it works

```mermaid
flowchart LR
    K[Hold right Command] --> M[Record microphone]
    K --> S[Screenshot of the<br>frontmost window]
    S --> O[OCR on the Mac<br>Apple Vision]
    O --> X[Screen text as prompt<br>and keywords]
    M --> R[OpenAI Realtime API<br>gpt-live-transcribe]
    X --> R
    R -->|text as you speak| T[Typed into the<br>focused field]
```

- **Screen context.** When you press the key, sawt takes a screenshot of the frontmost window and recognizes its text on your Mac with Apple's Vision framework. The screenshot never leaves your Mac. The recognized text and the name of the app go to the model as a prompt plus a list of keywords.
- **Live typing.** Audio streams to OpenAI's `gpt-live-transcribe` model over the Realtime API, and text is typed as it arrives. When you release the key, sawt checks the final transcript against what it typed and corrects any difference.
- **Works in any app.** Text is typed with synthesized key events, not pasted, so your clipboard stays untouched. It works while right Command is held without triggering Command shortcuts. Right-Command shortcuts such as right Cmd+C still work.

The [design document](docs/design.md) explains the decisions behind this, with the measurements they're based on.

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 16 or later, to build from source
- An OpenAI API key with access to `gpt-live-transcribe`. Transcription costs about $0.017 per minute of dictation, billed to your OpenAI account.

## Install

sawt isn't notarized yet, so you build it from source:

```sh
git clone https://github.com/angelol/sawt.git
cd sawt
scripts/build-app.sh
open build/Sawt.app
```

`build-app.sh` builds a release version and signs it with your Apple Development certificate if you have one. macOS ties the permissions below to the app's signature, so a stable signature keeps them across rebuilds. Without a certificate the app is signed ad hoc, and you'll have to grant the permissions again after each rebuild. To keep sawt, move `build/Sawt.app` to `/Applications`.

## Setup

sawt runs in the menu bar. On first launch it opens its settings window:

1. Paste your OpenAI API key and click **Save**. sawt checks the key with OpenAI and stores it in your Keychain.
2. Grant the permissions:

| Permission | Used for |
|---|---|
| Accessibility | Detecting the right Command key and typing into other apps |
| Microphone | Recording while you hold right Command |
| Screen Recording | Reading the text in the window you dictate into. Optional: dictation works without it, just without screen context. |

After granting Accessibility, quit sawt from the menu bar and open it again.

## Usage

- **Dictate:** click into a text field, hold right Command, speak, release.
- **Shortcuts:** right Cmd+C and other right-Command shortcuts work as before. If you press another key before any text has been typed, sawt cancels the dictation.
- **Consecutive dictations** continue the text with a space. After a line break or at the start of a field, no space is added.
- **Switching apps** during a dictation stops the typing; the full transcript is copied to the clipboard.
- **Menu bar icon:** a microphone when ready, red while recording, a warning sign when something went wrong. Click it to see the message.

## Settings

| Setting | Default | Notes |
|---|---|---|
| Microphone | System default | |
| Noise reduction | Laptop or room microphone | Choose "Headset" for a close microphone |
| Use screen text as context | On | |
| Accuracy | High | Higher accuracy waits a little longer before typing: at High, text starts about 1.7 s after you start speaking (0.85 s at Low). The complete text arrives about 0.8 s after you release the key at every level. |
| Languages | Any | e.g. `en, de` to limit transcription to these languages |
| Debug log | Off | Writes timings and transcripts to `~/Library/Logs/Sawt/sawt.log` |

## Privacy

- Your audio, the text recognized on your screen and the name of the app you dictate into are sent to OpenAI for transcription. The screenshot itself stays on your Mac and is never written to disk. You can turn screen context off in the settings.
- Your API key is stored in the macOS Keychain and sent only to OpenAI.
- sawt keeps no audio, screenshots or transcripts after a dictation, unless you turn on the debug log.
- sawt sees which key you press while right Command is held, to detect shortcuts. Between dictations it only notes *that* a key was pressed or the mouse was clicked, never which key.

## Limitations

- sawt depends on OpenAI's service and your network connection.
- English was the language tested most. Other languages that `gpt-live-transcribe` supports should work but haven't been tested in depth.
- The hotkey is fixed to right Command.
- Not yet signed with a Developer ID or notarized, so there's no download; you build it yourself.

## Development

```text
Sources/
  Sawt/              the menu bar app (AppKit + SwiftUI)
  SawtCore/          protocol, context and typing logic, no UI dependencies
  realtime-harness/  command-line tool for experiments with the Realtime API
Tests/SawtCoreTests/ unit tests
scripts/             app bundle build, self-tests, end-to-end test
docs/design.md       design decisions and measurements
```

```sh
swift build                  # build everything
swift test                   # unit tests
scripts/build-app.sh         # build and sign build/Sawt.app
scripts/self-test.sh         # complete dictations against the live API (needs OPENAI_API_KEY)
scripts/e2e-test.sh          # real hotkey, typing into TextEdit and screen capture (needs permissions)
```

The self-tests and the harness read `OPENAI_API_KEY` from the environment or from a `.env` file in the repository root. They synthesize speech with macOS `say` and cost a few cents per run. See [CONTRIBUTING.md](CONTRIBUTING.md) for more.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
