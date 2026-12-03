#!/usr/bin/env sh
# Wrap any long terminal command so it shows up on your Hardpoint keyboard
# slots (blue while running, green on success, red on failure) and pressing the
# lit slot focuses its tmux pane.
#
# Usage:
#   hp-run.sh cargo build --release
#   hp-run.sh pytest -q

set -eu

if [ "$#" -eq 0 ]; then
    echo "usage: $(basename "$0") <command> [args...]" >&2
    exit 2
fi

bin="${HARDPOINT_BIN:-$HOME/.local/bin/hardpoint}"
if [ ! -x "$bin" ]; then
    bin="$(command -v hardpoint || true)"
fi

session="cmd-$$"
title="$*"
dir="$(pwd)"

emit() {
    if [ -n "$bin" ]; then
        "$bin" emit --source shell --session "$session" --state "$1" --title "$title" --directory "$dir" >/dev/null 2>&1 || true
    fi
}

cleanup() {
    code=$?
    if [ "$code" -eq 0 ]; then
        emit done
    else
        emit failed
    fi
    exit "$code"
}
trap cleanup EXIT INT TERM

emit running
"$@"
