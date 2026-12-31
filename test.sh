#!/bin/bash
# Checks statusline.sh output against known inputs, using a throwaway home folder.
# Usage: ./test.sh [path to statusline.sh]
script="${1:-$(cd "$(dirname "$0")" && pwd)/statusline.sh}"
tmp=$(mktemp -d) || exit 1
export HOME="$tmp" CLAUDE_CONFIG_DIR="$tmp/cfg" TZ=America/New_York
unset CLAUDE_CODE_EFFORT_LEVEL CLAUDE_CODE_BRIDGE_SESSION_ID
trap 'rm -rf "$tmp"; rm -f "/tmp/claude/statusline-usage-${CLAUDE_CONFIG_DIR//[^A-Za-z0-9]/_}.json"' EXIT
mkdir -p "$CLAUDE_CONFIG_DIR"
echo '{"effortLevel":"high"}' > "$CLAUDE_CONFIG_DIR/settings.json"
echo '{"oauthAccount":{"emailAddress":"me@example.com"}}' > "$CLAUDE_CONFIG_DIR/.claude.json"
failed=0
limits='"rate_limits":{"five_hour":{"used_percentage":23,"resets_at":1798720000},"seven_day":{"used_percentage":55,"resets_at":1782990000}}'

# check <name> <expected text> <json>
check() {
    local out
    out=$(printf '%s' "$3" | bash "$script" | sed $'s/\x1b\\[[0-9;]*m//g')
    if [[ "$out" == *"$2"* ]]; then echo "ok   $1"
    else echo "FAIL $1: expected '$2' in '$out'"; failed=1; fi
}
tokens() { echo "{\"context_window\":{\"context_window_size\":2000000,\"current_usage\":{\"input_tokens\":$1}},$limits}"; }

check "model and account" "Opus 1M | me@example.com" "{\"model\":{\"display_name\":\"Opus (1M context)\"},$limits}"
check "effort"            "effort: high"             "{$limits}"
check "tokens below 1k"   "999/2m (0%)"              "$(tokens 999)"
check "tokens in k"       "62k/2m (3%)"              "$(tokens 61500)"
check "tokens in m"       "1.3m/2m (62%)"            "$(tokens 1254000)"
check "5h reset"          "5h 23% @07:26"            "{$limits}"
check "7d reset with DST" "7d 55% @Jul 2, 07:00"     "{$limits}"
check "empty input"       "Claude"                   ""

repo="$tmp/repo"; git init -q "$repo"; printf 'a\nb\n' > "$repo/f"
git -C "$repo" add f; git -C "$repo" -c user.name=t -c user.email=t@example.com commit -qm x
git -C "$repo" checkout -qb feature; printf 'a\nc\nd\n' > "$repo/f"
check "git branch and diff" "repo@feature (+2 -1)"   "{\"cwd\":\"$repo\",$limits}"
export CLAUDE_CODE_BRIDGE_SESSION_ID=x
check "remote control"    "rc ●"                     "{$limits}"
exit $failed
