#!/bin/sh
# Checks `onair setup-claude`, `claude-hook` and `onair mcp` against a scratch settings file and
# the running OnAir app. Does not touch ~/.claude. Usage: sh validate-integrations.sh
cd "$(dirname "$0")" || exit 1
swift build --product onair >/dev/null 2>&1 || { echo "build failed"; exit 1; }
O="$PWD/.build/debug/onair"
T=$(mktemp -d)
S="$T/settings.json"
export ONAIR_CLAUDE_SETTINGS="$S"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
expect() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
hooks() { grep -c 'claude-hook' "$S"; }

echo '{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}' > "$S"
echo n | "$O" setup-claude >/dev/null
expect "declining changes nothing" "$(hooks)" 0
"$O" setup-claude --yes >/dev/null
expect "adds the three hooks" "$(hooks)" 3
expect "keeps existing settings" "$(grep -c '"model" : "opus"\|echo mine' "$S")" 2
expect "backs up the old file" "$([ -f "$S.onair-backup" ] && echo yes)" yes
expect "second run says already set up" "$("$O" setup-claude --yes | grep -c 'already set up')" 1
expect "second run adds nothing" "$(hooks)" 3
echo 'not json' > "$S"
"$O" setup-claude --yes >/dev/null 2>&1
expect "broken settings file refused and untouched" "$(cat "$S")" 'not json'

for payload in '{"hook_event_name":"UserPromptSubmit","session_id":"v1"}' \
               '{"hook_event_name":"Notification","session_id":"v1","message":"validate"}' \
               '{"hook_event_name":"Stop","session_id":"v1"}' 'garbage' ''; do
  echo "$payload" | "$O" claude-hook; expect "hook exits 0 for: ${payload:-empty}" $? 0
done

R=$(printf '%s\n%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notify","arguments":{"title":"validate-mcp","level":"attention"}}}' | "$O" mcp)
expect "mcp lists approve" "$(echo "$R" | grep -c '"approve"')" 1
expect "mcp notify succeeds" "$(echo "$R" | grep -c 'Sent\.')" 1
sleep 2
F=$(echo '{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"onair://feed"}}' | "$O" mcp)
expect "feed shows the notification" "$(echo "$F" | grep -q 'validate-mcp' && echo yes)" yes
expect "feed has no Mac app items" "$(echo "$F" | grep -c 'macApp')" 0

rm -rf "$T"
echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
