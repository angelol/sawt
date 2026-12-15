#!/bin/bash
# Runs the dictation self-tests against the live OpenAI API (costs well under $0.05).
# Needs OPENAI_API_KEY in the environment or in ./.env. Speech is synthesized with `say`.
# Usage: scripts/self-test.sh [path to Sawt binary]
set -u
cd "$(dirname "$0")/.."
BIN="${1:-.build/debug/Sawt}"
if [ -z "${OPENAI_API_KEY:-}" ] && [ -f .env ]; then set -a; . ./.env; set +a; fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

say -o "$T/names.wav" --data-format=LEI16@24000 "Adaeze and Tomasz, can you check whether the Qdrant cluster and the Temporal workers are ready, and whether the Zitadel client was updated? Mirjam asked about Vaultwarden too."
say -o "$T/short.wav" --data-format=LEI16@24000 "Hello, this is a quick test."
python3 -c "
import struct,sys
n=24000*2
d=b'\x00\x00'*n
sys.stdout.buffer.write(b'RIFF'+struct.pack('<I',36+len(d))+b'WAVEfmt '+struct.pack('<IHHIIHH',16,1,1,24000,48000,2,16)+b'data'+struct.pack('<I',len(d))+d)" > "$T/silence.wav"
for i in 1 2 3 4 5 6; do cat <<EOF
This is paragraph $i of a longer dictation. We are testing whether sawt keeps up with continuous speech for about a minute, and whether the final transcript matches what was typed live.
EOF
done > "$T/long.txt"
say -o "$T/long.wav" --data-format=LEI16@24000 -f "$T/long.txt"

pass=0; failed=()
run() {
    local name="$1"; shift
    printf '%-44s' "$name"
    if out="$("$BIN" --self-test "$@" 2>&1)" && grep -q "SELF-TEST PASSED" <<<"$out"; then
        echo "passed  $(grep -o 'expected words found: [0-9]* of [0-9]*' <<<"$out")"; pass=$((pass + 1))
    else
        echo "FAILED"; failed+=("$name"); echo "$out" | tail -15 | sed 's/^/    /'
    fi
}

run "names with screen context"            "$T/names.wav" --context Tests/fixtures/slack-context.txt --expect Adaeze,Tomasz,Qdrant,Temporal,Zitadel,Mirjam,Vaultwarden --min-matches 6
run "no screen context"                    "$T/short.wav" --expect quick,test
run "press shorter than 100 ms"            "$T/short.wav" --hold 0.05 --expect-empty
run "hold without speaking"                "$T/silence.wav" --expect-empty
run "shortcut (right Cmd+C) before text"   "$T/short.wav" --shortcut-at 0.2 --expect-empty
run "second press while finishing"         "$T/short.wav" --second-press --expect quick,test
run "next hold while finishing"            "$T/short.wav" --overlapping-hold --expect-contains "test. Hello"
run "invalid language code"                "$T/short.wav" --languages xx-invalid --allow-notification --expect quick,test
run "invalid API key"                      "$T/short.wav" --invalid-key --expect-error
run "two dictations in a row (app silent)" "$T/short.wav" --twice --expect-contains "test. Hello"
run "two dictations, key pressed between"   "$T/short.wav" --twice --input-between --expect-contains "test.Hello"
run "two dictations, app reports text"      "$T/short.wav" --twice --input-between --cursor text --expect-contains "test. Hello"
run "app reports start of field"            "$T/short.wav" --cursor start --expect-contains "Hello"
run "one-minute dictation"                 "$T/long.wav" --expect "paragraph six","final transcript matches"

echo
echo "$pass passed, ${#failed[@]} failed"
[ ${#failed[@]} -eq 0 ]
