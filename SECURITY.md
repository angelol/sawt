# Security policy

sawt reads the text on your screen, records your microphone, types into other apps and holds an OpenAI API key, so security problems matter here.

## Reporting a vulnerability

Please don't open a public issue. Report it privately through GitHub: on the repository's **Security** tab, click **Report a vulnerability**.

Include what an attacker could do, the steps to reproduce it, and the sawt version or commit. You'll get a reply within a week. Once a fix is available, the problem will be described in the release notes, with credit to you if you want it.

## Supported versions

Only the latest release and the `main` branch receive fixes.

## Scope

In scope, for example:

- screen text, audio, transcripts or the API key reaching anyone other than OpenAI;
- the API key being stored or logged in plain text;
- typed text reaching an app other than the one that was focused when the dictation started;
- another process controlling sawt or reading its data.

Out of scope: what OpenAI does with the audio and text it receives (see OpenAI's policies), and attacks that require the attacker to already control your user account.
