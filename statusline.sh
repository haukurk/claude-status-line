#!/bin/bash
# Maintained at: https://github.com/haukurk/claude-status-line
# Single line: Model | tokens | %used | %remain | think | 5h bar @reset | 7d bar @reset | extra

set -f  # disable globbing
VERSION="1.1.1"

IFS= read -r -d '' input

if [ -z "$input" ]; then
    printf "Claude"
    exit 0
fi

# ANSI colors matching oh-my-posh theme
blue='\033[38;2;0;153;255m'
orange='\033[38;2;255;176;85m'
green='\033[38;2;0;160;0m'
cyan='\033[38;2;46;149;153m'
red='\033[38;2;255;85;85m'
yellow='\033[38;2;230;200;0m'
purple='\033[38;2;167;139;250m'
white='\033[38;2;220;220;220m'
dim='\033[2m'
reset='\033[0m'

# Format token counts (e.g., 50k / 200k) into $REPLY, without starting a process
format_tokens() {
    local num=$1 v
    if [ "$num" -ge 1000000 ]; then
        printf -v v '%d.%06d' $(( num / 1000000 )) $(( num % 1000000 ))
        printf -v v '%.1f' "$v"
        REPLY="${v%.0}m"
    elif [ "$num" -ge 1000 ]; then
        printf -v v '%d.%03d' $(( num / 1000 )) $(( num % 1000 ))
        printf -v REPLY '%.0fk' "$v"
    else
        REPLY=$num
    fi
}

# Set $REPLY to the color escape for a usage percentage.
# At ≥90% the color pulses between two red shades based on wall-clock seconds,
# so a refresh lands on a different frame each time and the segment feels alive.
# Usage: usage_color <pct>
usage_color() {
    local pct=$1
    if [ "$pct" -ge 90 ]; then
        if [ $(( now % 2 )) -eq 0 ]; then
            REPLY='\033[38;2;255;85;85m'
        else
            REPLY='\033[38;2;255;160;160m'
        fi
    elif [ "$pct" -ge 70 ]; then REPLY=$orange
    elif [ "$pct" -ge 50 ]; then REPLY=$yellow
    else REPLY=$green
    fi
}

# Resolve config directory: CLAUDE_CONFIG_DIR (set by alias) or default ~/.claude
claude_config_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# Print a file's modification time as epoch seconds
file_mtime() {
    case "$OSTYPE" in
        darwin*|*bsd*) stat -f %m "$1" 2>/dev/null ;;
        *)             stat -c %Y "$1" 2>/dev/null ;;
    esac
}

# Return 0 (true) if $1 > $2 using semantic versioning
version_gt() {
    local a="${1#v}" b="${2#v}"
    local IFS='.'
    read -r a1 a2 a3 <<< "$a"
    read -r b1 b2 b3 <<< "$b"
    a1=${a1:-0}; a2=${a2:-0}; a3=${a3:-0}
    b1=${b1:-0}; b2=${b2:-0}; b3=${b3:-0}
    [ "$a1" -gt "$b1" ] 2>/dev/null && return 0
    [ "$a1" -lt "$b1" ] 2>/dev/null && return 1
    [ "$a2" -gt "$b2" ] 2>/dev/null && return 0
    [ "$a2" -lt "$b2" ] 2>/dev/null && return 1
    [ "$a3" -gt "$b3" ] 2>/dev/null && return 0
    return 1
}
# ===== Extract data from JSON =====
# This script runs every few seconds in every open session, so one jq call reads
# everything (input, settings, version cache) and formats the reset times.
settings_path="$claude_config_dir/settings.json"
[ -r "$settings_path" ] || settings_path=/dev/null
version_cache_file="/tmp/claude/statusline-version-cache.json"
version_src="$version_cache_file"
[ -r "$version_src" ] || version_src=/dev/null

# Account config lives at $CLAUDE_CONFIG_DIR/.claude.json when CLAUDE_CONFIG_DIR is
# set, otherwise at $HOME/.claude.json. The label prefers email, then display name.
account_path="$HOME/.claude.json"
[ -n "$CLAUDE_CONFIG_DIR" ] && [ -f "$CLAUDE_CONFIG_DIR/.claude.json" ] && account_path="$CLAUDE_CONFIG_DIR/.claude.json"
[ -r "$account_path" ] || account_path=/dev/null

IFS=$'\x1f' read -r now model_name size input_tokens cache_create cache_read cwd effort_val latest_tag account_label \
    builtin_five_hour_pct builtin_five_hour_reset five_hour_reset five_hour_iso \
    builtin_seven_day_pct builtin_seven_day_reset seven_day_reset seven_day_iso <<< "$(
    jq -r --rawfile settings "$settings_path" --rawfile version "$version_src" \
          --rawfile account "$account_path" '
        def file($raw): ($raw | fromjson?) // {};
        def epoch: tonumber? // null | if . == 0 then null else . end;
        def local($f): epoch | if . then strflocaltime($f) else "" end;
        def iso: epoch | if . then todate else "" end;
        (.rate_limits.five_hour // {}) as $f | (.rate_limits.seven_day // {}) as $s |
        [ (now | floor),
          (.model.display_name // "Claude" | sub(" *\\((?<n>[0-9.]*[kKmM]*) context\\)"; " \(.n)")),  # "(1M context)" → "1M"
          (.context_window.context_window_size // 200000),
          (.context_window.current_usage.input_tokens // 0),
          (.context_window.current_usage.cache_creation_input_tokens // 0),
          (.context_window.current_usage.cache_read_input_tokens // 0),
          (.cwd // ""),
          (file($settings).effortLevel // ""),
          (file($version).tag_name // ""),
          (file($account).oauthAccount | .emailAddress // .displayName // ""),
          ($f.used_percentage // ""), ($f.resets_at // ""),
          ($f.resets_at | local("%H:%M")), ($f.resets_at | iso),
          ($s.used_percentage // ""), ($s.resets_at // ""),
          ($s.resets_at | local("%b %-d, %H:%M")), ($s.resets_at | iso)
        ] | map(tostring) | join("\u001f")' <<< "$input" 2>/dev/null
)"
[ -n "$now" ] || now=$(date +%s)
[ -n "$model_name" ] || model_name="Claude"

# Context window
[ "${size:-0}" -eq 0 ] 2>/dev/null && size=200000

# Token usage
current=$(( input_tokens + cache_create + cache_read ))
format_tokens "$current"; used_tokens=$REPLY
format_tokens "$size"; total_tokens=$REPLY

if [ "$size" -gt 0 ]; then
    pct_used=$(( current * 100 / size ))
else
    pct_used=0
fi

# Check reasoning effort
effort_level="${CLAUDE_CODE_EFFORT_LEVEL:-${effort_val:-medium}}"

# ===== Build single-line output =====
out=""
out+="${blue}${model_name}${reset}"

# Active account (login email)
if [ -n "$account_label" ]; then
    out+=" ${dim}|${reset} "
    out+="${purple}${account_label}${reset}"
fi

# Current working directory
if [ -n "$cwd" ]; then
    display_dir="${cwd##*/}"
    git_branch=$(git -C "${cwd}" rev-parse --abbrev-ref HEAD 2>/dev/null)
    out+=" ${dim}|${reset} "
    out+="${cyan}${display_dir}${reset}"
    if [ -n "$git_branch" ]; then
        out+="${dim}@${reset}${green}${git_branch}${reset}"
        shortstat=$(git -C "${cwd}" diff --shortstat 2>/dev/null)
        git_stat=""
        if [ -n "$shortstat" ]; then
            added=0; deleted=0
            [[ "$shortstat" =~ ([0-9]+)\ insertion ]] && added=${BASH_REMATCH[1]}
            [[ "$shortstat" =~ ([0-9]+)\ deletion ]] && deleted=${BASH_REMATCH[1]}
            [ $(( added + deleted )) -gt 0 ] && git_stat="+$added -$deleted"
        fi
        [ -n "$git_stat" ] && out+=" ${dim}(${reset}${green}${git_stat%% *}${reset} ${red}${git_stat##* }${reset}${dim})${reset}"
    fi
fi

out+=" ${dim}|${reset} "
out+="${orange}${used_tokens}/${total_tokens}${reset} ${dim}(${reset}${green}${pct_used}%${reset}${dim})${reset}"
out+=" ${dim}|${reset} "
out+="effort: "
case "$effort_level" in
    low)    out+="${dim}${effort_level}${reset}" ;;
    medium) out+="${orange}med${reset}" ;;
    high)   out+="${green}${effort_level}${reset}" ;;
    xhigh)  out+="${purple}${effort_level}${reset}" ;;
    max)    out+="${red}${effort_level}${reset}" ;;
    *)      out+="${green}${effort_level}${reset}" ;;
esac

# Remote Control: the session is bridged to claude.ai (followable/controllable
# from another device) when CLAUDE_CODE_BRIDGE_SESSION_ID is set in the env,
# which the statusline subprocess inherits. Claude Code does not (yet) expose
# this in the statusline JSON, so the env var is the signal.
if [ -n "$CLAUDE_CODE_BRIDGE_SESSION_ID" ]; then
    out+=" ${dim}|${reset} "
    out+="${white}rc${reset} ${green}●${reset}"
fi

# ===== Cross-platform OAuth token resolution (from statusline.sh) =====
# Tries credential sources in order: env var → macOS Keychain → Linux creds file → GNOME Keyring
get_oauth_token() {
    local token=""

    # 1. Explicit env var override
    if [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
        echo "$CLAUDE_CODE_OAUTH_TOKEN"
        return 0
    fi

    # 2. macOS Keychain (Claude Code appends a SHA256 hash of CLAUDE_CONFIG_DIR to the service name)
    if command -v security >/dev/null 2>&1; then
        local keychain_svc="Claude Code-credentials"
        if [ -n "$CLAUDE_CONFIG_DIR" ]; then
            local dir_hash
            dir_hash=$(echo -n "$CLAUDE_CONFIG_DIR" | shasum -a 256 | cut -c1-8)
            keychain_svc="Claude Code-credentials-${dir_hash}"
        fi
        local blob
        blob=$(security find-generic-password -s "$keychain_svc" -w 2>/dev/null)
        if [ -n "$blob" ]; then
            token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
            if [ -n "$token" ] && [ "$token" != "null" ]; then
                echo "$token"
                return 0
            fi
        fi
    fi

    # 3. Linux credentials file
    local creds_file="${claude_config_dir}/.credentials.json"
    if [ -f "$creds_file" ]; then
        token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
        if [ -n "$token" ] && [ "$token" != "null" ]; then
            echo "$token"
            return 0
        fi
    fi

    # 4. GNOME Keyring via secret-tool
    if command -v secret-tool >/dev/null 2>&1; then
        local blob
        blob=$(timeout 2 secret-tool lookup service "Claude Code-credentials" 2>/dev/null)
        if [ -n "$blob" ]; then
            token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
            if [ -n "$token" ] && [ "$token" != "null" ]; then
                echo "$token"
                return 0
            fi
        fi
    fi

    echo ""
}

# ===== LINE 2 & 3: Usage limits with progress bars =====
# First, try to use rate_limits data provided directly by Claude Code in the JSON input.
# This is the most reliable source — no OAuth token or API call required.
use_builtin=false
if [ -n "$builtin_five_hour_pct" ] || [ -n "$builtin_seven_day_pct" ]; then
    use_builtin=true
fi

# Cache setup — shared across all Claude Code instances to avoid rate limits
cache_file="/tmp/claude/statusline-usage-${claude_config_dir//[^A-Za-z0-9]/_}.json"
cache_max_age=60  # seconds between API calls
[ -d /tmp/claude ] || mkdir -p /tmp/claude

needs_refresh=true
usage_data=""

# When builtin values are all zero AND reset timestamps are missing, it likely indicates
# an API failure on Claude's side — fall through to cached data instead of displaying
# misleading 0%. Genuine zero responses (after a billing reset) still include valid
# resets_at timestamps, so we trust those.
effective_builtin=false
if $use_builtin; then
    # Trust builtin if any percentage is non-zero
    if { [ -n "$builtin_five_hour_pct" ] && [ "$(printf '%.0f' "$builtin_five_hour_pct" 2>/dev/null)" != "0" ]; } || \
       { [ -n "$builtin_seven_day_pct" ] && [ "$(printf '%.0f' "$builtin_seven_day_pct" 2>/dev/null)" != "0" ]; }; then
        effective_builtin=true
    fi
    # Also trust if reset timestamps are present — genuine zero responses include valid reset times
    if ! $effective_builtin; then
        if { [ -n "$builtin_five_hour_reset" ] && [ "$builtin_five_hour_reset" != "null" ] && [ "$builtin_five_hour_reset" != "0" ]; } || \
           { [ -n "$builtin_seven_day_reset" ] && [ "$builtin_seven_day_reset" != "null" ] && [ "$builtin_seven_day_reset" != "0" ]; }; then
            effective_builtin=true
        fi
    fi
fi

if ! $effective_builtin; then
    if [ -f "$cache_file" ] && [ -s "$cache_file" ]; then
        cache_mtime=$(file_mtime "$cache_file")
        cache_age=$(( now - cache_mtime ))
        if [ "$cache_age" -lt "$cache_max_age" ]; then
            needs_refresh=false
        fi
        usage_data=$(cat "$cache_file" 2>/dev/null)
    fi

    # Fetch fresh data if cache is stale (shared across all Claude Code instances to avoid rate limits)
    if $needs_refresh; then
        touch "$cache_file"  # stampede lock: prevent parallel panes from fetching simultaneously
        token=$(get_oauth_token)
        if [ -n "$token" ] && [ "$token" != "null" ]; then
            response=$(curl -s --max-time 10 \
                -H "Accept: application/json" \
                -H "Content-Type: application/json" \
                -H "Authorization: Bearer $token" \
                -H "anthropic-beta: oauth-2025-04-20" \
                -H "User-Agent: claude-code/2.1.34" \
                "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)
            # Only cache valid usage responses (not error/rate-limit JSON)
            if [ -n "$response" ] && echo "$response" | jq -e '.five_hour' >/dev/null 2>&1; then
                usage_data="$response"
                echo "$response" > "$cache_file"
            fi
        fi
    fi
fi

# Cross-platform ISO to epoch conversion
# Converts ISO 8601 timestamp (e.g. "2025-06-15T12:30:00Z" or "2025-06-15T12:30:00.123+00:00") to epoch seconds.
# Properly handles UTC timestamps and converts to local time.
iso_to_epoch() {
    local iso_str="$1"

    # Try GNU date first (Linux) — handles ISO 8601 format automatically
    local epoch
    epoch=$(date -d "${iso_str}" +%s 2>/dev/null)
    if [ -n "$epoch" ]; then
        echo "$epoch"
        return 0
    fi

    # BSD date (macOS) - handle various ISO 8601 formats
    local stripped="${iso_str%%.*}"          # Remove fractional seconds (.123456)
    stripped="${stripped%%Z}"                 # Remove trailing Z
    stripped="${stripped%%+*}"               # Remove timezone offset (+00:00)
    stripped="${stripped%%-[0-9][0-9]:[0-9][0-9]}"  # Remove negative timezone offset

    # Check if timestamp is UTC (has Z or +00:00 or -00:00)
    if [[ "$iso_str" == *"Z"* ]] || [[ "$iso_str" == *"+00:00"* ]] || [[ "$iso_str" == *"-00:00"* ]]; then
        # For UTC timestamps, parse with timezone set to UTC
        epoch=$(env TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
    else
        epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
    fi

    if [ -n "$epoch" ]; then
        echo "$epoch"
        return 0
    fi

    return 1
}

# Format ISO reset time to compact local time
# Usage: format_reset_time <iso_string> <style: time|datetime|date>
format_reset_time() {
    local iso_str="$1"
    local style="$2"
    { [ -z "$iso_str" ] || [ "$iso_str" = "null" ]; } && return

    # Parse ISO datetime and convert to local time (cross-platform)
    local epoch
    epoch=$(iso_to_epoch "$iso_str")
    [ -z "$epoch" ] && return

    # Format based on style
    # Try GNU date first (Linux), then BSD date (macOS)
    # Previous implementation piped BSD date through sed/tr, which always returned
    # exit code 0 from the last pipe stage, preventing the GNU date fallback from
    # ever executing on Linux.
    local formatted=""
    case "$style" in
        time)
            formatted=$(date -d "@$epoch" +"%H:%M" 2>/dev/null) || \
            formatted=$(date -j -r "$epoch" +"%H:%M" 2>/dev/null)
            ;;
        datetime)
            formatted=$(date -d "@$epoch" +"%b %-d, %H:%M" 2>/dev/null) || \
            formatted=$(date -j -r "$epoch" +"%b %-d, %H:%M" 2>/dev/null)
            ;;
        *)
            formatted=$(date -d "@$epoch" +"%b %-d" 2>/dev/null) || \
            formatted=$(date -j -r "$epoch" +"%b %-d" 2>/dev/null)
            ;;
    esac
    [ -n "$formatted" ] && echo "$formatted"
}

sep=" ${dim}|${reset} "

if $effective_builtin; then
    # ---- Use rate_limits data provided directly by Claude Code in JSON input ----
    # resets_at values are Unix epoch integers in this source
    if [ -n "$builtin_five_hour_pct" ]; then
        five_hour_pct=$(printf "%.0f" "$builtin_five_hour_pct")
        usage_color "$five_hour_pct"; five_hour_color=$REPLY
        out+="${sep}${white}5h${reset} ${five_hour_color}${five_hour_pct}%${reset}"
        if [ -n "$builtin_five_hour_reset" ] && [ "$builtin_five_hour_reset" != "null" ]; then
            [ -n "$five_hour_reset" ] && out+=" ${dim}@${five_hour_reset}${reset}"
        fi
    fi

    if [ -n "$builtin_seven_day_pct" ]; then
        seven_day_pct=$(printf "%.0f" "$builtin_seven_day_pct")
        usage_color "$seven_day_pct"; seven_day_color=$REPLY
        out+="${sep}${white}7d${reset} ${seven_day_color}${seven_day_pct}%${reset}"
        if [ -n "$builtin_seven_day_reset" ] && [ "$builtin_seven_day_reset" != "null" ]; then
            [ -n "$seven_day_reset" ] && out+=" ${dim}@${seven_day_reset}${reset}"
        fi
    fi

    # Cache builtin values so they're available as fallback when API is unavailable.
    # Convert epoch resets_at to ISO 8601 for compatibility with the API-format cache parser.
    _fh_reset_json="null"
    [ -n "$five_hour_iso" ] && _fh_reset_json="\"$five_hour_iso\""
    _sd_reset_json="null"
    [ -n "$seven_day_iso" ] && _sd_reset_json="\"$seven_day_iso\""
    printf '{"five_hour":{"utilization":%s,"resets_at":%s},"seven_day":{"utilization":%s,"resets_at":%s}}' \
        "${builtin_five_hour_pct:-0}" "$_fh_reset_json" \
        "${builtin_seven_day_pct:-0}" "$_sd_reset_json" > "$cache_file" 2>/dev/null
elif [ -n "$usage_data" ] && echo "$usage_data" | jq -e '.five_hour' >/dev/null 2>&1; then
    # ---- Fall back: API-fetched usage data ----
    # ---- 5-hour (current) ----
    five_hour_pct=$(echo "$usage_data" | jq -r '.five_hour.utilization // 0' | awk '{printf "%.0f", $1}')
    five_hour_reset_iso=$(echo "$usage_data" | jq -r '.five_hour.resets_at // empty')
    five_hour_reset=$(format_reset_time "$five_hour_reset_iso" "time")
    usage_color "$five_hour_pct"; five_hour_color=$REPLY

    out+="${sep}${white}5h${reset} ${five_hour_color}${five_hour_pct}%${reset}"
    [ -n "$five_hour_reset" ] && out+=" ${dim}@${five_hour_reset}${reset}"

    # ---- 7-day (weekly) ----
    seven_day_pct=$(echo "$usage_data" | jq -r '.seven_day.utilization // 0' | awk '{printf "%.0f", $1}')
    seven_day_reset_iso=$(echo "$usage_data" | jq -r '.seven_day.resets_at // empty')
    seven_day_reset=$(format_reset_time "$seven_day_reset_iso" "datetime")
    usage_color "$seven_day_pct"; seven_day_color=$REPLY

    out+="${sep}${white}7d${reset} ${seven_day_color}${seven_day_pct}%${reset}"
    [ -n "$seven_day_reset" ] && out+=" ${dim}@${seven_day_reset}${reset}"

    # ---- Extra usage ----
    extra_enabled=$(echo "$usage_data" | jq -r '.extra_usage.is_enabled // false')
    if [ "$extra_enabled" = "true" ]; then
        extra_pct=$(echo "$usage_data" | jq -r '.extra_usage.utilization // 0' | awk '{printf "%.0f", $1}')
        extra_used=$(echo "$usage_data" | jq -r '.extra_usage.used_credits // 0' | LC_NUMERIC=C awk '{printf "%.2f", $1/100}')
        extra_limit=$(echo "$usage_data" | jq -r '.extra_usage.monthly_limit // 0' | LC_NUMERIC=C awk '{printf "%.2f", $1/100}')
        # Validate: if values are empty or contain unexpanded variables, show simple "enabled" label
        if [ -n "$extra_used" ] && [ -n "$extra_limit" ] && [[ "$extra_used" != *'$'* ]] && [[ "$extra_limit" != *'$'* ]]; then
            usage_color "$extra_pct"; extra_color=$REPLY
            out+="${sep}${white}extra${reset} ${extra_color}\$${extra_used}/\$${extra_limit}${reset}"
        else
            out+="${sep}${white}extra${reset} ${green}enabled${reset}"
        fi
    fi
else
    # No valid usage data — show placeholders
    out+="${sep}${white}5h${reset} ${dim}-${reset}"
    out+="${sep}${white}7d${reset} ${dim}-${reset}"
fi

# ===== Update check (cached, 24h TTL) =====
version_cache_max_age=86400  # 24 hours

version_needs_refresh=true

if [ -s "$version_cache_file" ]; then
    vc_mtime=$(file_mtime "$version_cache_file")
    vc_age=$(( now - vc_mtime ))
    if [ "$vc_age" -lt "$version_cache_max_age" ]; then
        version_needs_refresh=false
    fi
fi

# Fetch in a detached background process so Claude Code's statusline timeout
# can't kill curl mid-flight and leave an empty cache file.
if $version_needs_refresh; then
    (
        tmp=$(mktemp "${version_cache_file}.XXXXXX" 2>/dev/null) || exit 0
        vc_response=$(curl -s --max-time 5 \
            -H "Accept: application/vnd.github+json" \
            "https://api.github.com/repos/haukurk/claude-status-line/releases/latest" 2>/dev/null)
        if [ -n "$vc_response" ] && echo "$vc_response" | jq -e '.tag_name' >/dev/null 2>&1; then
            printf '%s' "$vc_response" > "$tmp" && mv "$tmp" "$version_cache_file"
        else
            rm -f "$tmp"
        fi
    ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true
fi

update_line=""
if [ -n "$latest_tag" ] && version_gt "$latest_tag" "$VERSION"; then
    update_line="\n${dim}Update available: ${latest_tag} → https://github.com/haukurk/claude-status-line${reset}"
fi

# Output
printf "%b" "$out$update_line"

exit 0
