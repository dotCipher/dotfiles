#!/usr/bin/env sh
# Example Hardpoint `actions.agent_press` helper.
#
# Pressing a lit agent key focuses the matching tmux pane (preferring the
# currently attached tmux session) and raises your terminal window without
# injecting keystrokes or submitting an answer.
# Pressing a device-watch alert key posts a desktop notification with the
# alert summary.
#
# Environment variables provided by Hardpoint:
#   HARDPOINT_KEY, HARDPOINT_SOURCE, HARDPOINT_SESSION,
#   HARDPOINT_TITLE, HARDPOINT_DIRECTORY, HARDPOINT_STATE
#
# Optional: set HARDPOINT_TERMINAL="Alacritty" (or Ghostty, iTerm2, Terminal, WezTerm).

set -eu

# Login services (launchd/systemd) run with a minimal PATH; include Homebrew/local bins.
PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
export PATH

# Debounce rapid repeats (e.g. holding a key) so concurrent presses cannot pile up.
stamp="${XDG_STATE_HOME:-$HOME/.local/state}/hardpoint/focus.stamp"
now="$(date +%s)"
if [ -f "$stamp" ]; then
    prev="$(cat "$stamp" 2>/dev/null || echo 0)"
    if [ "$prev" = "$now" ]; then
        exit 0
    fi
fi
mkdir -p "$(dirname "$stamp")" 2>/dev/null || true
printf '%s\n' "$now" > "$stamp" 2>/dev/null || true

notify() {
    # Pass text via argv so arbitrary titles cannot break AppleScript quoting.
    if command -v osascript >/dev/null 2>&1; then
        osascript - "$1" "$2" <<'APPLESCRIPT' >/dev/null 2>&1 &
on run argv
    display notification (item 2 of argv) with title (item 1 of argv)
end run
APPLESCRIPT
    fi
}

source_name="${HARDPOINT_SOURCE:-hardpoint}"
session_id="${HARDPOINT_SESSION:-}"
title="${HARDPOINT_TITLE:-}"
state="${HARDPOINT_STATE:-}"
dir="${HARDPOINT_DIRECTORY:-}"

if [ "$source_name" = "hardpoint" ] || [ "$state" = "alert" ]; then
    notify "Hardpoint alert" "${title:-${session_id:-alert}}"
    exit 0
fi

# Fallback: if OpenCode's directory/title was missing at event time (e.g. a
# brand-new session or subagent), resolve it from OpenCode's local API and
# walk parentID to the top-level session.
if [ "$source_name" = "opencode" ] && [ -n "$session_id" ] && { [ -z "$dir" ] || [ -z "$title" ]; } && command -v python3 >/dev/null 2>&1; then
    resolved=$(python3 - "$session_id" <<'PY' 2>/dev/null || true
import base64, json, os, pathlib, sys, urllib.request
sid = sys.argv[1]
svc_path = pathlib.Path(os.environ.get("XDG_STATE_HOME") or pathlib.Path.home() / ".local/state") / "opencode/service.json"
svc = json.loads(svc_path.read_text())
url = svc.get("url", "").rstrip("/")
if not (url.startswith("http://127.0.0.1") or url.startswith("http://localhost") or url.startswith("http://[::1]")):
    sys.exit(0)
auth = base64.b64encode(f"opencode:{svc.get('password', '')}".encode()).decode()
def fetch(s):
    req = urllib.request.Request(f"{url}/api/session/{s}", headers={"Authorization": f"Basic {auth}"})
    return json.loads(urllib.request.urlopen(req, timeout=2).read()).get("data", {})
d = fetch(sid)
seen = {sid}
while d.get("parentID") and d["parentID"] not in seen:
    seen.add(d["parentID"])
    parent = fetch(d["parentID"])
    if parent:
        d = parent
    else:
        break
t = (d.get("title") or "").replace("|", " ").replace("\n", " ")
p = (d.get("location", {}).get("directory") or "").replace("|", "").replace("\n", "")
print(f"{t}|{p}")
PY
    )
    if [ -n "$resolved" ]; then
        r_title="${resolved%%|*}"
        r_dir="${resolved#*|}"
        [ -z "$title" ] && [ -n "$r_title" ] && title="$r_title"
        [ -z "$dir" ] && [ -n "$r_dir" ] && dir="$r_dir"
    fi
fi

title="${title:-${session_id:-session}}"

focused=""
if [ -n "$dir" ] && command -v tmux >/dev/null 2>&1; then
    client_info=$(tmux list-clients -F '#{client_tty}|#{session_name}' 2>/dev/null | head -n 1 || true)
    client="${client_info%%|*}"
    active_session="${client_info#*|}"
    [ "$active_session" = "$client_info" ] && active_session=""

    # Match priority:
    #   1. Exact directory + agent pane in the currently attached tmux session
    #   2. Longest parent/child directory prefix (e.g. git worktree) + agent pane in active session
    #   3. Exact directory (any command) in active session
    #   4. Exact or prefix directory + agent pane in any tmux session
    pane=$(
        tmux list-panes -a -F '#{session_name}|#{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{pane_current_path}' 2>/dev/null \
        | awk -F '|' -v dir="$dir" -v cur="$active_session" '
            {
                p = $4
                exact = (p == dir)
                prefix = (!exact && length(p) > 1 && (index(dir, p "/") == 1 || index(p, dir "/") == 1))
                if (!exact && !prefix) next
                is_agent = ($3 ~ /opencode|claude|codex|node/)
                is_cur = (cur != "" && $1 == cur)
                if (is_cur && is_agent && exact) { p1 = $2; exit }
                if (is_cur && is_agent && prefix && length(p) > p2_len) { p2 = $2; p2_len = length(p) }
                if (is_cur && exact && !p3) { p3 = $2 }
                if (is_agent && exact && !p4) { p4 = $2 }
                if (is_agent && prefix && length(p) > p5_len) { p5 = $2; p5_len = length(p) }
                if (!p6) { p6 = $2 }
            }
            END {
                if (p1) print p1
                else if (p2) print p2
                else if (p3) print p3
                else if (p4) print p4
                else if (p5) print p5
                else if (p6) print p6
            }
        '
    )
    if [ -n "$pane" ]; then
        target_session="${pane%%:*}"
        target_window="${pane%.*}"
        if [ -n "$client" ] && [ "$target_session" != "$active_session" ]; then
            tmux switch-client -c "$client" -t "$target_session" 2>/dev/null || true
        fi
        tmux select-window -t "$target_window" 2>/dev/null || true
        tmux select-pane -t "$pane" 2>/dev/null || true
        focused="$pane"
    fi
fi

# Raise the configured terminal via `open -a` (fast, needs no AppleEvents/Automation permission).
if command -v open >/dev/null 2>&1; then
    term="${HARDPOINT_TERMINAL:-}"
    if [ -z "$term" ]; then
        for candidate in Alacritty Ghostty WezTerm iTerm2 Terminal; do
            if pgrep -xi "$candidate" >/dev/null 2>&1; then
                term="$candidate"
                break
            fi
        done
    fi
    if [ -n "$term" ]; then
        open -a "$term" >/dev/null 2>&1 || true
    fi
fi

if [ -n "$focused" ]; then
    notify "Hardpoint · $state" "$title ($focused)"
else
    notify "Hardpoint · $state" "$title"
fi
