#!/usr/bin/env bash
# Confirmation popup. Shows a prepared summary and, on YES, relaunches the park
# script with --force via `run-shell -b` so the real work runs as a child of the
# tmux server rather than inside this (soon to be closed) popup.
# Usage: confirm.sh <summary-file> <park-script> <target-id>
set -uo pipefail

SUMMARY="${1:-}"
SCRIPT="${2:-}"
TARGET="${3:-}"

[ -f "$SUMMARY" ] || { printf 'tmux-park: confirmation data missing\n'; sleep 2; exit 1; }

clear 2>/dev/null || true
cat "$SUMMARY"
rm -f "$SUMMARY"

printf 'Type YES to park, anything else to cancel: '
IFS= read -r answer

if [ "$answer" = "YES" ]; then
	tmux run-shell -b "'$SCRIPT' --force '$TARGET'"
	printf '\nParking...\n'
	sleep 1
else
	tmux display-message "tmux-park: cancelled" 2>/dev/null || true
fi
