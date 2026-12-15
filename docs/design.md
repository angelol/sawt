# sawt design

This document describes how sawt works and why it works that way. Most decisions rest on measurements against the OpenAI Realtime API; those are collected in [Measured API behaviour](#measured-api-behaviour).

## Goal

While the user holds the right Command key in any app, sawt records their speech and types the transcript into the focused text field as they speak. To spell names, identifiers and uncommon words correctly, sawt reads the text visible in the frontmost window and passes it to the speech model as context.

Out of scope: a configurable hotkey, a preview overlay, rewriting or reformatting the text, voice commands, translation, and platforms other than macOS.

## Components

| Component | File | Role |
|---|---|---|
| Hotkey monitor | `Sources/Sawt/Platform/HotkeyMonitor.swift` | Session event tap: right Command down/up, other keys during a hold, key presses and clicks between dictations |
| Audio recorder | `Sources/Sawt/Platform/AudioRecorder.swift` | AVAudioEngine input, converted to mono PCM16 at 24 kHz in 100 ms chunks |
| Context capture | `Sources/Sawt/Platform/ContextCapture.swift` | ScreenCaptureKit screenshot of the frontmost window, Vision OCR |
| Cursor context | `Sources/Sawt/Platform/CursorContext.swift` | Accessibility: the character before the text cursor |
| Typer | `Sources/Sawt/Platform/Typer.swift` | Synthesized key events that type Unicode text and Backspace |
| Dictation controller | `Sources/Sawt/Dictation/DictationController.swift` | Runs one dictation from key press to final text |
| Realtime client | `Sources/SawtCore/Realtime/` | WebSocket client and event parsing for a transcription session |
| Screen context | `Sources/SawtCore/Context/ScreenContext.swift` | Turns OCR text into the session's `prompt` and `keywords` |
| Typing planner | `Sources/SawtCore/Typing/TypingPlanner.swift` | Turns transcript events into keystrokes: ordering, spacing, corrections |

`SawtCore` has no dependency on AppKit and is covered by unit tests. The controller talks to the hardware-facing parts through small protocols (`Sources/Sawt/Dictation/Ports.swift`), so the self-tests can run a complete dictation with audio from a file.

## A dictation, step by step

```mermaid
sequenceDiagram
    actor User
    participant Tap as Hotkey monitor
    participant C as Dictation controller
    participant Mic as Audio recorder
    participant OCR as Context capture
    participant API as OpenAI Realtime API
    participant T as Typer

    User->>Tap: hold right Command
    Tap->>C: press
    par in parallel
        C->>Mic: start recording (audio is buffered)
        C->>OCR: screenshot + OCR of frontmost window
    end
    OCR-->>C: screen text
    C->>API: session.update (prompt + keywords)
    C->>API: buffered audio, then live audio
    loop while speaking
        API-->>C: transcript delta
        C->>T: type text
    end
    User->>Tap: release right Command
    C->>API: input_audio_buffer.commit
    API-->>C: final transcript
    C->>T: correct the typed text if the final differs
```

1. **Key press.** sawt remembers the frontmost app, starts the microphone, starts the screenshot and OCR, and takes a pre-opened WebSocket connection. Audio is buffered from the start, so nothing is lost while the context is prepared.
2. **Context.** The screenshot covers only the frontmost window. Vision recognizes its text on the device. A line naming the app plus the start of the text, up to 1024 characters, become the `prompt`; every distinct word becomes a `keyword`.
3. **Streaming.** sawt sends `session.update` and the buffered audio right behind it, then streams live audio. A WebSocket delivers messages in order, so the settings apply to all of the audio without waiting for the server's confirmation.
4. **Typing.** Each transcript delta is typed as it arrives, while the user is still holding right Command.
5. **Release.** sawt commits the audio once. When the final transcript arrives, sawt compares it with what it typed and corrects the difference with Backspace and retyping.

## Decisions

### Transcription model: `gpt-live-transcribe`

OpenAI's `gpt-realtime` models accept images, which looked like a direct way to pass the screenshot. They are speech-to-speech models, though: they answer after the user stops speaking, may rephrase or act on what was said, and don't support the transcription endpoints. `gpt-live-transcribe` streams text while audio arrives and accepts text context (`prompt`, `keywords`, `languages`). sawt therefore turns the screenshot into text on the device and passes that text.

### Screen text as prompt and keywords

The `prompt` is limited to 1024 characters, much less than the text of a typical window. The `keywords` list had no limit in testing. sawt sends both:

- the start of the screen text as the prompt, cut at a line break, after a short line naming the app: "Text visible in the user's Slack window:". OpenAI recommends describing the scene in a transcription prompt rather than restating the task, and every character of instructions costs a character of screen text. Without readable screen text (no Screen Recording permission, or OCR failed), the prompt is only "The user is dictating into Slack.";
- every distinct word of the screen text as keywords, in order of first appearance, with surrounding punctuation and forbidden characters (`<`, `>`, CR, LF) removed.

There is no selection or ranking of words, so this step adds no measurable time. In a test with Slack-like screen text and synthesized speech, the names came out as follows:

| Context sent | Result |
|---|---|
| None | "A dies entomage", "Drant cluster", "Zedital client", "MergeM" |
| Prompt only (cut to 1024 characters) | Most names right; missed "Zitadel", which came after the cut |
| Keywords only (194 words) | All names right: Adaeze, Tomasz, Qdrant, Temporal, Zitadel, Mirjam, Vaultwarden |
| Prompt and keywords | All names right, and identifiers formatted ("OPS-877") |

With a real voice and real OCR, the app's name "Sawt" was transcribed as "Salt" when it wasn't on screen and correctly when it was.

OCR always runs at the accurate recognition level; there is no setting for it. On a rendered copy of the test screen, the fast level took 238 ms and missed two names with diacritics (Szczepański, Joaquín); the accurate level took 402 ms and found all 14 names. A faster setting that breaks the feature it exists for would only lead to misconfiguration. OCR gives up after one second and the dictation continues without context. Because audio is buffered, a slow OCR delays the text but loses no words.

### One audio turn per dictation

OpenAI's realtime transcription guide suggests detecting pauses on the client and committing the audio at each pause. `gpt-live-transcribe` treats every committed turn as its own sentence, so a commit at a pause inside a sentence breaks it:

> "Please send the invoice to Jana Kowalski." / "At Acme GmbH by Friday, and mention that the migration" / "Is blocked on the database upgrade."

Partial text streams live within a single turn, so committing only once, at key release, loses nothing. Single turns of 7 and 11 minutes worked: partial text arrived throughout, the final transcript arrived about 0.75 s after the commit, and it matched the joined partial text exactly.

### Typing while right Command is held

Text is typed while the user still holds right Command, which most apps would read as Command shortcuts (Cmd+W closes a window). sawt posts key events from a private-state `CGEventSource`, with all modifier flags cleared, at the session event tap, one event pair per character with the character set through `keyboardSetUnicodeString`. Posting those cleared flags at the HID tap would clear the right Command state the watchdog checks and end recording early. A test typed letters behind common shortcuts, space (Spotlight), backtick, digits and Backspace without firing any shortcut in Ghostty, Chrome, Slack and other apps.

The hotkey monitor ignores key presses from sawt's own process so that typing the previous transcript can't cancel a new hold. If the user presses another key before sawt types any text for the current dictation, sawt cancels the dictation and lets the shortcut through.

Typing doesn't use the clipboard, so the user's clipboard is never touched.

### Corrections

Delta events only append text. When the final transcript arrives, sawt compares it with the typed text and emits Backspaces for the differing end plus the correct text. Backspace counts are in grapheme clusters, so accented letters and emoji are deleted as one character. A correction that would delete more than 40 characters is skipped and logged: with one turn per dictation, an early difference would otherwise delete everything after it. In all tests the final transcript equalled the joined deltas.

### Spacing between dictations

The model starts every transcript with a space. sawt drops it, and adds exactly one space only when the new text continues non-whitespace text, so consecutive dictations don't run together ("correctly.And"). To decide:

1. sawt asks the app, through Accessibility, for the character before the cursor.
2. If the app can't answer reliably, sawt adds the space only when the previous dictation went to the same app, ended in a non-whitespace character, and the user hasn't pressed a key or clicked since. Pressing Enter to send a message therefore resets it.

Terminals (Ghostty, Terminal, iTerm2, WezTerm, kitty, Alacritty, Warp, Hyper) count as not answering: they expose their whole scrollback as one text area and report the cursor at position 0 regardless of where it is. A reported position 0 in a non-empty field also counts as not answering.

### Latency

| Step | Measured |
|---|---|
| Key press to first microphone audio | about 170–260 ms |
| Screenshot | about 64 ms |
| OCR (accurate) | about 400 ms |
| Key press to audio streaming, with a pre-opened connection | about 0.5 s with screen context (screenshot and OCR); about 14 ms without |
| First speech to first transcript delta | about 1.6–1.8 s at the default accuracy (High); 0.8–0.9 s at Low |
| Delta received to text typed | under 1 ms in the controller |
| Key release to final transcript | about 0.75–0.85 s |

The accuracy setting maps to the API's `delay` parameter, which sets how long the model waits for more audio before emitting text. Measured on the same 10-second recording:

| Accuracy (`delay`) | First text | Share of the text typed when speech ends | Final transcript after release |
|---|---|---|---|
| Low (`low`) | 0.8–0.9 s | 90% | 0.73–0.81 s |
| High (`high`, default) | 1.6–1.8 s | 87% | 0.74–0.84 s |
| Highest (`xhigh`) | 2.3–2.4 s | 83% | 0.83–0.88 s |

A higher level only delays the start of the live text; the complete text is there equally fast after release. sawt therefore defaults to High and labels the setting "Accuracy" rather than "Latency".

A spare WebSocket connection is opened ahead of time and replaced after each dictation, so a dictation doesn't wait for the handshake. A session lasts at most 60 minutes; the spare is replaced before it gets near that age. If a session isn't ready 4 seconds after the key press (for example, the spare died while the Mac slept), sawt opens a new connection and sends the buffered audio again.

### Errors

Every problem is shown in the menu bar: the icon changes to a warning sign and the menu shows the message until the next dictation starts. A macOS notification is posted as well when notifications are allowed. Text already typed stays in place; if the transcript couldn't be typed completely, it is copied to the clipboard.

- A missing or rejected API key opens the settings window. The key is checked with OpenAI when it is saved and when the app starts.
- If OpenAI rejects the session settings (for example, an invalid language code), sawt retries once with only the model set, so dictation still works, and reports which setting was rejected.
- A press shorter than 100 ms ends without a commit, because the API rejects commits with less audio.
- If the user switches apps during a dictation, typing stops and the final transcript goes to the clipboard.
- If no final transcript arrives within 30 seconds of the commit, the dictation ends with an error.
- While the previous dictation finishes typing, sawt buffers audio for one more dictation. If the target app changes before the handoff, sawt discards the buffered audio.

## Privacy

- The screenshot stays in memory on the Mac; it is never written to disk or sent anywhere.
- Audio and the recognized screen text are sent to OpenAI. The settings window says so, and screen context can be turned off.
- The API key is stored in the macOS Keychain.
- Nothing is kept after a dictation unless the debug log is turned on. The debug log contains timings and transcripts and is written to `~/Library/Logs/Sawt/sawt.log`.

## Measured API behaviour

Measured with `realtime-harness` (`Sources/realtime-harness`) against `gpt-live-transcribe` in December 2026. The OpenAI documentation didn't state most of these.

| Behaviour | Result |
|---|---|
| `prompt` length limit | 1024 characters; longer prompts are rejected with `string_above_max_length` |
| `keywords` limit | none reached: 10,240 keywords (91,000 characters) and a single 1,000-character keyword were accepted |
| Minimum commit | 100 ms of audio (`input_audio_buffer_commit_empty`) |
| `delay` setting | accepted, although the API reference says it is only supported for `gpt-realtime-whisper` |
| Context across turns | not used: each committed turn starts a new sentence |
| `item_id` timing | appears on the first delta, before the commit; first appearance matches the spoken order |
| Errors | an `error` event carries the `event_id` of the client event that caused it; the session stays open |
| Long turns | single turns of 7 and 11 minutes transcribed completely |
| Silence-only turn | empty transcript, no error |
| Session length | 60 minutes (from the Realtime documentation) |

## Testing

| Level | How to run | What it covers |
|---|---|---|
| Unit tests | `swift test` | Event parsing, session configuration, prompt and keyword building, turn ordering, spacing, corrections |
| Self-tests | `scripts/self-test.sh` | Complete dictations through the real controller against the live API, with audio synthesized by `say`: screen context, no context, short press, silence, shortcut cancel, second press, invalid language, invalid key, consecutive dictations, a one-minute dictation |
| Component self-tests | `Sawt --self-test-mic`, `--self-test-ocr`, `--self-test-paste`, `--self-test-key`, `--self-test-cursor`, `--render-settings` | Microphone, OCR accuracy and speed, pasting into the settings window, API key check, Accessibility cursor queries, settings layout |
| End-to-end | `scripts/e2e-test.sh` | The signed app with the real event tap, typing into TextEdit, screenshot and OCR |
| API experiments | `swift run realtime-harness` | Protocol behaviour, limits and timings |

## Limitations

- English was the only language tested in depth.
- The fallback for spacing between dictations can't see cursor moves made without a key press or click (for example, by another app).
- A correction larger than 40 characters is skipped, which leaves the live text in place.
- Distribution needs a Developer ID signature and notarization; until then, sawt is built from source.
