# sawt: context-aware live dictation (requirements draft)

Status: draft for review. Nothing has been built yet.

## Goal

While the user holds the right Command key in any application, sawt records their speech and types the transcribed text into the focused text field as they speak. To transcribe names, identifiers and uncommon words correctly, sawt reads the text visible in the active window and passes it to the speech model as context.

## Scope

### In scope (v1)

- macOS desktop app that runs in the background (menu bar item, no Dock icon).
- One user, one machine, and the user's own OpenAI API key.
- Transcription with OpenAI `gpt-live-transcribe` over the Realtime API (WebSocket transcription session).
- Context taken from a screenshot of the frontmost window, turned into text locally by OCR.

### Out of scope (v1)

- A configurable hotkey or hotkey mode.
- A floating overlay or any other preview of the text. Text goes straight into the text field.
- Selecting or filtering keywords from the OCR text. The raw OCR text is used as it is (see R4).
- A second correction pass with a vision LLM after the transcript is final.
- Sending the screenshot image to any remote service.
- Windows and Linux.
- Speaker labels, timestamps, translation, voice commands, or rewriting the text ("make this more formal").

## Functional requirements

### R1. Hotkey

- R1.1 The hotkey is the right Command key, held down. Pressing it starts a dictation; releasing it stops the dictation. This is fixed and not configurable.
- R1.2 It works whichever application is frontmost. The left Command key is ignored.
- R1.3 Right Command is also used in normal shortcuts (e.g. right Cmd+C). If any other key is pressed while right Command is held, and sawt has not typed anything yet, sawt cancels the dictation silently and lets the shortcut through. The spike showed that sawt's own typed keystrokes don't reach its own event tap, so every key press the tap sees during a hold comes from the user.

### R2. Capture on key press

These steps start together, in parallel, the moment right Command goes down:

- R2.1 Remember the frontmost application.
- R2.2 Take a screenshot of the frontmost window only, not the whole screen.
- R2.3 Start recording from the microphone. Audio is recorded from the moment of the key press so the first words are not lost.
- R2.4 Open the Realtime WebSocket transcription session. If possible, keep a connection open or pre-opened so this step adds no latency.

### R3. Local OCR

- R3.1 Run OCR on the screenshot on the device with Apple's Vision framework (`VNRecognizeTextRequest`).
- R3.2 Use the fast recognition level if the accurate level is too slow to meet the latency target in N2. Measure both.
- R3.3 Output: the recognized text lines in reading order, joined by newlines.
- R3.4 If OCR fails, or takes longer than a timeout (proposed: 500 ms), continue without context. Dictation must never fail because of OCR.

### R4. Passing context to the model

- R4.1 Send the OCR text as the session's `prompt` (`audio.input.transcription.prompt`) with a short fixed prefix, e.g. "Text visible on the user's screen while they dictate:".
- R4.2 Do not send `keywords` in v1.
- R4.3 The prompt has a length limit. The docs don't give a number; a request over the limit is rejected. sawt truncates the OCR text to a configured maximum length before sending. The maximum is found by testing (see Q1).
- R4.4 If the prompt is still rejected, retry the session once without a prompt so the dictation continues.
- R4.5 Languages: by default send none. Settings can set `languages` (e.g. `["en", "de"]`).

### R5. Streaming audio

- R5.1 Audio format: mono PCM16 at 24 kHz, as in the OpenAI examples.
- R5.2 Hold the recorded audio in a local buffer until the session has accepted the context (R4). Then send the buffer and stream the rest of the audio live. This ensures the context applies to all of the audio. The cost is a short delay before audio reaches the model (see N2).
- R5.3 Turn detection: none on the server (the model doesn't support `server_vad` or `semantic_vad`). As the OpenAI realtime transcription guide prescribes, sawt detects pauses in speech locally (client-side VAD) and sends `input_audio_buffer.commit` at each pause while recording continues. A dictation is therefore a series of turns. When right Command is released, sawt commits the last turn.
- R5.3.1 sawt never commits an empty buffer (the API returns an error for that). If no audio was added since the last commit, no commit is sent.
- R5.3.2 The pause length that ends a turn is tuned during the build. It must be long enough that turns don't split words or short hesitations.
- R5.4 `delay` is configurable in settings. Proposed default: `low`.
- R5.5 The menu bar icon shows when sawt is recording.
- R5.6 Dictations of at least 10 minutes must work without losing text. Committing at pauses (R5.3) keeps each turn short however long the dictation is.
- R5.7 A Realtime session lasts at most 60 minutes. A pre-opened connection (R2.4) is replaced before it reaches that age, and never during a dictation.
- R5.8 Noise reduction (`audio.input.noise_reduction`) is configurable in settings: off, `near_field` (headset) or `far_field` (laptop microphone). Proposed default: `far_field`.

### R6. Typing the text

- R6.1 Each partial transcript (`conversation.item.input_audio_transcription.delta` event) is typed into the focused text field as soon as it arrives.
- R6.2 Typing uses synthesized keyboard events that carry Unicode text (`CGEvent` with `keyboardSetUnicodeString`), not the clipboard, so the user's clipboard is not touched.
- R6.3 The right Command key is still held while text is typed. The synthesized events must carry no modifier flags, so the app reads them as plain text and not as Command shortcuts. Verified by a spike (see Q2): events from a private-state `CGEventSource`, flags cleared, posted at the HID event tap (`.cghidEventTap`).
- R6.4 Text is typed in order. If deltas arrive faster than they can be typed, they are queued.
- R6.4.1 Events from different turns can arrive out of order. sawt matches every event to its turn by `item_id` and types turns in the order they were spoken. Deltas of a later turn wait in the queue until the earlier turn's final transcript has been handled (R6.5).
- R6.4.2 sawt inserts a space between turns where needed, so the end of one turn and the start of the next don't run together.
- R6.5 Delta events only carry new text to append; the API has no event that replaces earlier text. The guide still warns that later output can correct earlier partial text. So when a turn's final transcript arrives (the `...completed` event), sawt compares it with what it has typed for that turn. If they differ, sawt deletes the differing end of the turn's typed text with Backspace and types the correct text. If they are the same, nothing more happens. Because turns are short (R5.3), these corrections stay small.
- R6.6 If the frontmost application changes during a dictation, sawt stops typing at once. When the final transcript arrives, it is copied to the clipboard and a notification says so.
- R6.7 If the transcript is empty (e.g. the key was held without speaking), nothing is typed.

### R7. Settings

- OpenAI API key, stored in the macOS Keychain.
- Microphone selection.
- Context on/off.
- OCR recognition level (fast/accurate).
- Maximum prompt length.
- `delay`, `languages` and noise reduction.

### R8. Permissions and first run

- R8.1 sawt needs the Microphone, Screen Recording, and Accessibility permissions (Accessibility for detecting the right Command key and for typing into other apps).
- R8.2 On first run, sawt explains each permission and opens the right System Settings page.
- R8.3 If Screen Recording is denied, dictation still works without context.

## Non-functional requirements

- N1. Privacy: the screenshot never leaves the device and is not written to disk. Only the OCR text and the audio are sent to OpenAI. The settings window states that visible screen text is sent to OpenAI when context is on.
- N2. Latency targets. These cover only the steps sawt controls. When the user starts speaking, and how quickly the model sends its first delta after speech starts, are outside sawt's control and have no target. Proposed values, to be confirmed by measurement:
  - From key press to the buffered audio being sent with the context in place (screenshot, OCR and session setup, R5.2): under 600 ms. The OCR timeout in R3.4 caps the OCR part.
  - From a delta event arriving to its text being typed: under 50 ms.
  - From key release to `input_audio_buffer.commit` being sent: under 50 ms.
- N2.1 In the debug log (N3), sawt records each of these times plus the model's time from the first audio sent to the first delta received, so they can be measured.
- N3. No audio, transcripts or screenshots are kept after a dictation unless the user turns on an optional debug log.
- N4. Errors (network, invalid API key, rate limit) are shown as a macOS notification with a short, specific message. Text already typed stays in place.

## Proposed implementation

- Native Swift app (SwiftUI for settings; AppKit where needed).
- A `CGEventTap` (or `NSEvent` global monitor) on `flagsChanged` to detect the right Command key (key code 54) going down and up.
- ScreenCaptureKit for the window screenshot, Vision for OCR, AVAudioEngine for recording, `URLSessionWebSocketTask` for the Realtime API, `CGEvent` for typing.
- The API key is used directly from the app (no backend server), since this is a single-user tool.

## Open questions

- Q1. Prompt length limit: unknown until tested. If the OCR text of a typical window is much longer than the limit, simple truncation may drop the useful part. In that case we need a rule for which part to keep (e.g. the text closest to the cursor). That rule could be decided after measuring.
- Q2. Resolved: typing while right Command is held works. A spike (since removed from the repo) typed the full test text, including shortcut letters, space, backtick, digits and Backspace, without firing any shortcut in Ghostty (plain shell prompt), Chrome, Slack and the other apps the user tried. Right Command stays the hotkey with live typing. Original question, kept for reference: Typing while Command is held: some apps may read the physical modifier state instead of the flags on the event. In those apps typed text could trigger shortcuts. This needs a test in common apps (browser, Slack, a code editor, Terminal, a native text field) before the rest is built. If it fails in apps the user relies on, the user decides between two options once the result is known: (a) keep right Command and type the text only after the key is released, which loses the live typing, or (b) keep live typing and use a different hotkey that isn't a modifier, such as F13 or Fn.
- Q3. Does a `session.update` sent during a session apply to audio already sent? If yes, R5.2's buffering could be dropped and the first text would appear sooner. To be tested.
- Q4. Long dictations: resolved by the OpenAI docs, no spike needed. The guide prescribes committing at pauses detected on the client (R5.3), and a session can last 60 minutes (R5.7). Left for the build: tuning the pause length (R5.3.2).
- Q5. Two points the docs leave open, to check during the build: (a) The API reference says `delay` is "only supported with `gpt-realtime-whisper`", while the transcription guide uses it with `gpt-live-transcribe`. If the session rejects `delay`, drop the setting. (b) The docs say `gpt-transcribe` uses earlier turns as context, but don't say this for `gpt-live-transcribe`. The screen context (`prompt`) applies to every turn in the session either way.
