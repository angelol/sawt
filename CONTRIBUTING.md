# Contributing to sawt

Thanks for your interest. Bug reports, ideas and pull requests are welcome.

## Reporting bugs and suggesting features

Open an issue using one of the templates. For bugs, the debug log helps a lot: turn on **Debug log** in sawt's settings, reproduce the problem, and attach the relevant lines from `~/Library/Logs/Sawt/sawt.log`. The log contains your transcripts, so remove anything private before posting it.

For security problems, follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## Development setup

You need macOS 14 or later and Xcode 16 or later.

```sh
swift build          # build the app, the core library and the harness
swift test           # unit tests (no network, no permissions needed)
scripts/build-app.sh # build and sign build/Sawt.app
```

Run the app from the signed bundle (`open build/Sawt.app`), not with `swift run`: macOS grants Accessibility, Microphone and Screen Recording to the signed app.

## Tests

- **Unit tests** (`swift test`) cover `SawtCore`: event parsing, session configuration, prompt and keyword building, turn ordering, spacing and corrections. Add tests here for any change to that logic.
- **Self-tests** (`scripts/self-test.sh`) run complete dictations through the real controller against the live OpenAI API, with speech synthesized by `say`. They need `OPENAI_API_KEY` in the environment or in a `.env` file and cost a few cents per run. Run them before submitting changes to `Sources/Sawt/Dictation`.
- **End-to-end test** (`scripts/e2e-test.sh`) uses the signed app with the real hotkey, typing into TextEdit and screen capture. It needs the permissions described in the script.

The self-tests can't run in CI because they need an API key and macOS permissions; please mention in your pull request which ones you ran.

## Pull requests

- Keep a pull request to one change, and describe what it changes and why.
- Follow the existing code style: small types, comments that explain why rather than what, and no new dependencies without discussion.
- If a change rests on API behaviour that isn't documented by OpenAI, add the measurement to [docs/design.md](docs/design.md). `swift run realtime-harness --help` shows how to measure it.
- CI must pass: it builds the app and runs the unit tests.

By contributing, you agree that your contributions are licensed under the Apache License 2.0, like the rest of the project.
