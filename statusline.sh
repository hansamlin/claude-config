#!/bin/bash
# Read JSON input from stdin
input=$(cat)

# --- context-usage skill cache -------------------------------------------
# 把 Claude Code 餵進來的第一手 context_window 數字落地，讓 `context-usage`
# skill 的腳本讀得到（模型看不到 statusline 的輸出）。
# 刻意只用 sed，不用 jq —— 這樣分享給沒裝 jq 的人也能直接貼。
# 純加寫，失敗不影響下方顯示。
{
    # `:` 後面容許空白 —— payload 是否 pretty-print 不保證，兩種都要吃
    _cu_n() { printf '%s' "$input" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p"; }
    _cu_sid=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    _cu_mdl=$(printf '%s' "$input" | sed -n 's/.*"model"[[:space:]]*:[[:space:]]*{[^}]*"display_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    _cu_ti=$(_cu_n total_input_tokens); _cu_to=$(_cu_n total_output_tokens)
    _cu_ws=$(_cu_n context_window_size)
    if [ -n "$_cu_sid" ] && [ -n "$_cu_ws" ]; then
        mkdir -p "$HOME/.claude/context-usage"
        printf '{"session_id":"%s","model":{"display_name":"%s"},"context_window":{"total_input_tokens":%s,"total_output_tokens":%s,"context_window_size":%s}}\n' \
            "$_cu_sid" "$_cu_mdl" "${_cu_ti:-0}" "${_cu_to:-0}" "$_cu_ws" \
            > "$HOME/.claude/context-usage/${_cu_sid}.json" 2>/dev/null
    fi
} 2>/dev/null || true
# -------------------------------------------------------------------------

# Extract values using jq
MODEL=$(echo "$input" | jq -r '.model.display_name')
VERSION=v$(echo "$input" | jq -r '.version // empty')
[ -n "$VERSION" ] && MODEL_SEG="$VERSION | $MODEL" || MODEL_SEG="$MODEL"

# Get git branch if in a git repo
GIT_BRANCH=""
if git -c core.worktrees= rev-parse --git-dir > /dev/null 2>&1; then
    BRANCH=$(git branch --show-current 2>/dev/null)
    if [ -n "$BRANCH" ]; then
        GIT_BRANCH="$BRANCH"
    else
        # Detached HEAD state
        GIT_BRANCH=$(git rev-parse --short HEAD 2>/dev/null)
    fi
fi

# Get current directory
CURRENT_PATH=$(pwd)

# Detect worktree
GIT_WORKTREE=$(echo "$input" | jq -r '.workspace.git_worktree // empty')

# Build first line: path (+ [Worktree] if in worktree)
if [ -n "$GIT_WORKTREE" ]; then
    FIRST_LINE="$CURRENT_PATH [Worktree]"
else
    FIRST_LINE="$CURRENT_PATH"
fi

# Context usage: used/total (pct%) used, placed right after the model
CTX_USED=$(echo "$input" | jq -r '(.context_window.total_input_tokens // 0) + (.context_window.total_output_tokens // 0)')
CTX_TOTAL=$(echo "$input" | jq -r '.context_window.context_window_size // empty')
if [ -n "$CTX_TOTAL" ] && [ "$CTX_TOTAL" -gt 0 ]; then
    # Format a token count into a human-readable k/m string
    fmt_tokens() {
        awk -v n="$1" 'BEGIN {
            if (n >= 1000000) printf "%gm", n / 1000000;
            else if (n >= 1000) printf "%.0fk", n / 1000;
            else printf "%d", n;
        }'
    }
    USED_STR=$(fmt_tokens "$CTX_USED")
    TOTAL_STR=$(fmt_tokens "$CTX_TOTAL")
    CTX_PCT=$(awk -v u="$CTX_USED" -v t="$CTX_TOTAL" 'BEGIN { printf "%.1f", u / t * 100 }')
    CONTEXT_SEG=" | ${USED_STR}/${TOTAL_STR} (${CTX_PCT}%) used"
else
    CONTEXT_SEG=""
fi

# Render a usage bar (10 blocks) + colored percentage for a given used_percentage
# Optional $2 (resets_at, epoch seconds) and $3 (window length in seconds) insert a
# vertical line showing how much of the window has elapsed, like /usage does
render_bar() {
    pct="$1"
    resets_at="$2"
    window="$3"
    # Calculate filled blocks (0-10), rounding to nearest integer
    FILLED=$(printf "%.0f" "$(echo "$pct / 10" | bc -l)")
    # Clamp to 0-10
    [ "$FILLED" -lt 0 ] && FILLED=0
    [ "$FILLED" -gt 10 ] && FILLED=10

    # Choose color based on percentage
    PCT_INT=$(printf "%.0f" "$pct")
    if [ "$PCT_INT" -ge 90 ]; then
        BAR_COLOR=$'\e[38;2;210;70;30m'
    elif [ "$PCT_INT" -ge 80 ]; then
        BAR_COLOR=$'\e[38;2;220;144;0m'
    else
        BAR_COLOR=$'\e[38;2;34;168;89m'
    fi
    EMPTY_BG=$'\e[48;2;200;200;200m'
    MARK_COLOR=$'\e[38;2;0;0;0m'
    RESET=$'\e[0m'

    # Marker position (0-10): number of blocks to the left of the line, -1 = no line
    MARK=-1
    if [ -n "$resets_at" ]; then
        MARK=$(awk -v r="$resets_at" -v w="$window" -v now="$(date +%s)" 'BEGIN {
            e = (w - (r - now)) / w
            if (e < 0) e = 0
            if (e > 1) e = 1
            printf "%d", e * 10 + 0.5
        }')
    fi

    # Build the bar; the line occupies its own cell, so give it the background of the
    # part it sits in. Empty blocks are spaces with an explicit background (not ░, whose
    # shade depends on the terminal) so that the two match exactly
    BAR_STR=""
    i=0
    while [ "$i" -le 10 ]; do
        if [ "$i" -eq "$MARK" ]; then
            if [ "$i" -lt "$FILLED" ] || [ "$FILLED" -eq 10 ]; then
                MARK_BG="${BAR_COLOR/38;2/48;2}"
            else
                MARK_BG="$EMPTY_BG"
            fi
            BAR_STR="${BAR_STR}${MARK_BG}${MARK_COLOR}┃${RESET}"
        fi
        if [ "$i" -lt "$FILLED" ]; then
            BAR_STR="${BAR_STR}${BAR_COLOR}█"
        elif [ "$i" -lt 10 ]; then
            BAR_STR="${BAR_STR}${EMPTY_BG} ${RESET}"
        fi
        i=$((i + 1))
    done

    printf "%s %s%s%%%s" "$BAR_STR" "$BAR_COLOR" "$PCT_INT" "$RESET"
}

# Build third line: model + 5-hour rate limit as bar + reset time + 7-day bar
THIRD_LINE="${MODEL_SEG}${CONTEXT_SEG}"

FIVE_HOUR_PCT=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
if [ -n "$FIVE_HOUR_PCT" ]; then
    RESETS_AT=$(echo "$input" | jq -r '.rate_limits.five_hour.resets_at // empty')
    FIVE_HOUR_BAR=$(render_bar "$FIVE_HOUR_PCT" "$RESETS_AT" 18000)

    # Calculate reset time
    RESET_STR=""
    if [ -n "$RESETS_AT" ]; then
        NOW=$(date +%s)
        DIFF=$(( RESETS_AT - NOW ))
        if [ "$DIFF" -gt 0 ]; then
            HOURS=$(( DIFF / 3600 ))
            MINS=$(( (DIFF % 3600) / 60 ))
            if [ "$HOURS" -gt 0 ]; then
                RESET_STR=" | Resets in ${HOURS} hr ${MINS} min"
            else
                RESET_STR=" | Resets in ${MINS} min"
            fi
        fi
    fi

    THIRD_LINE="${THIRD_LINE} | 5h: ${FIVE_HOUR_BAR}${RESET_STR}"
fi

SEVEN_DAY_PCT=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')
if [ -n "$SEVEN_DAY_PCT" ]; then
    SEVEN_DAY_RESETS_AT=$(echo "$input" | jq -r '.rate_limits.seven_day.resets_at // empty')
    SEVEN_DAY_BAR=$(render_bar "$SEVEN_DAY_PCT" "$SEVEN_DAY_RESETS_AT" 604800)
    THIRD_LINE="${THIRD_LINE} | 7d: ${SEVEN_DAY_BAR}"
fi

# Output: line 1 (path), line 2 (branch if any), line 3 (model + rate limit)
printf "%s\n" "$FIRST_LINE"
[ -n "$GIT_BRANCH" ] && printf "↳ (%s)\n" "$GIT_BRANCH"
printf "%s" "$THIRD_LINE"
