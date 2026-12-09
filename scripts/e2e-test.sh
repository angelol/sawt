#!/bin/bash
# End-to-end test of the parts that need macOS permissions: the right-Command
# event tap, typing into another app while the key is held, and the screenshot
# plus OCR of the frontmost window. Audio comes from a file (synthesized with
# `say`); everything else is the real app code and the live OpenAI API.
#
# Runs the signed build/Sawt.app (so its own Accessibility and Screen Recording
# permissions apply). The terminal running this script needs Accessibility, to
# press right Command like a keyboard, and permission to control TextEdit and
# System Events (macOS asks on first run). Quits any running sawt first.
# Usage: scripts/e2e-test.sh   (after scripts/build-app.sh)
set -u
cd "$(dirname "$0")/.."
if [ -z "${OPENAI_API_KEY:-}" ] && [ -f .env ]; then set -a; . ./.env; set +a; fi
T="$(mktemp -d)"
SAWT_PID=""
cleanup() {
    [ -n "$SAWT_PID" ] && kill "$SAWT_PID" 2>/dev/null
    pkill -f -- "--self-test-live" 2>/dev/null
    osascript -e 'tell application "TextEdit" to close (every document whose name contains "sawt-e2e") saving no' >/dev/null 2>&1
    rm -rf "$T"
}
trap cleanup EXIT

[ -d build/Sawt.app ] || { echo "build/Sawt.app missing; run scripts/build-app.sh"; exit 1; }
pkill -x Sawt 2>/dev/null && sleep 1
swiftc -O scripts/e2e/keys.swift -o "$T/keys" || exit 1
say -o "$T/names.wav" --data-format=LEI16@24000 "Adaeze and Tomasz, can you check whether the Qdrant cluster and the Temporal workers are ready, and whether the Zitadel client was updated? Mirjam asked about Vaultwarden too."
DURATION=$(python3 -c "import os; print(round(os.path.getsize('$T/names.wav')/48000 + 0.3, 1))")

wait_for() {  # wait_for PATTERN SECONDS
    for _ in $(seq $(( $2 * 10 ))); do grep -q "$1" "$T/sawt.log" && return 0; sleep 0.1; done
    echo "timed out waiting for: $1"; tail -20 "$T/sawt.log"; exit 1
}
doc_text() { osascript -e 'tell application "TextEdit" to get text of document 1'; }

# A TextEdit document showing the Slack text, cursor at the end.
cp Tests/fixtures/slack-context.txt "$T/sawt-e2e.txt"
printf '\nDictation: ' >> "$T/sawt-e2e.txt"
open -a TextEdit "$T/sawt-e2e.txt"
sleep 2
osascript -e 'tell application "TextEdit" to activate' >/dev/null
sleep 0.5
"$T/keys" cmd-end
BEFORE="$(doc_text)"

touch "$T/sawt.log"
# The API key comes from the Keychain if saved in sawt's settings, else from the environment.
open -n -W --stdout "$T/sawt.log" --stderr "$T/sawt.log" --env "OPENAI_API_KEY=${OPENAI_API_KEY:-}" \
    build/Sawt.app --args --self-test-live "$T/names.wav" 2 &
SAWT_PID=$!
wait_for READY 10
grep -q "screen recording permission: true" "$T/sawt.log" || { echo "sawt has no Screen Recording permission"; exit 1; }
sleep 2  # let the pre-opened connection open

failures=0
echo "1. dictation into TextEdit with right Command held"
"$T/keys" rcmd-down
sleep "$DURATION"
"$T/keys" rcmd-up
wait_for "DICTATION DONE 1" 40
sleep 0.5
AFTER="$(doc_text)"
TYPED="${AFTER#"$BEFORE"}"
echo "   typed: $TYPED"
found=0
for w in Adaeze Tomasz Qdrant Temporal Zitadel Mirjam Vaultwarden; do grep -q "$w" <<<"$TYPED" && found=$((found + 1)); done
echo "   names found: $found of 7"
grep -E "screen context ready|continuing without screen context" "$T/sawt.log" | sed 's/^/   /'
grep -E "first text typed|commit sent|final transcript:" "$T/sawt.log" | sed -E 's/final transcript: .*/final transcript received/; s/^/   /'
if [ "$found" -lt 6 ]; then echo "   FAILED"; failures=$((failures + 1)); else echo "   passed"; fi
[ "$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true')" = "TextEdit" ] \
    || { echo "   FAILED: TextEdit is no longer frontmost (a shortcut fired?)"; failures=$((failures + 1)); }

echo "2. right Cmd+C before speaking cancels the dictation"
BEFORE2="$(doc_text)"
"$T/keys" rcmd-down
sleep 0.15
"$T/keys" cmd-c
sleep 1.5
"$T/keys" rcmd-up
wait_for "DICTATION DONE 2" 10
sleep 1
if [ "$(doc_text)" = "$BEFORE2" ] && grep -q "cancelled, right Command was used for a shortcut" "$T/sawt.log"; then
    echo "   passed"
else
    echo "   FAILED"; failures=$((failures + 1)); tail -10 "$T/sawt.log" | sed 's/^/   /'
fi

echo
[ $failures -eq 0 ] && echo "all end-to-end tests passed" || echo "$failures end-to-end test(s) failed"
exit $failures
