#!/usr/bin/env bash
# Strip stale parked records from a tmux-resurrect save file, in place.
#
# Installed on @resurrect-hook-post-save-layout, which resurrect runs at
# save.sh:246 -- after the save file is fully written and BEFORE the
# files_differ/symlink decision. That closes the one real race: a continuum save
# that started before a park's kill and finished after it would otherwise put
# the parked window straight back into `last`.
#
# A record is dropped only when BOTH hold:
#   - its (session, window index) matches a live park entry, and
#   - that (session, window index) does not currently exist in tmux.
# The second condition means a park entry whose names happen to collide with a
# real, running window can never cause that window to be dropped.
#
# Usage: filter_save.sh <resurrect-save-file>
set -uo pipefail

PARK_CMD="filter-save"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

TAB="$(printf '\t')"
FILE="${1:-}"
[ -n "$FILE" ] && [ -f "$FILE" ] || exit 0

ENTRIES="$(entries_dir)"
[ -d "$ENTRIES" ] || exit 0

work="$(mktemp "${TMPDIR:-/tmp}/tmux-park-filter.XXXXXXXX")" || exit 0
parked="$(mktemp "${TMPDIR:-/tmp}/tmux-park-keys.XXXXXXXX")" || { rm -f "$work"; exit 0; }
live="$(mktemp "${TMPDIR:-/tmp}/tmux-park-live.XXXXXXXX")" || { rm -f "$work" "$parked"; exit 0; }
trap 'rm -f "$work" "$parked" "$live"' EXIT

# --- keys of everything currently parked ------------------------------------

for d in "$ENTRIES"/*; do
	[ -f "$d/manifest" ] || continue
	sess=""
	while IFS="$TAB" read -r kind a _rest; do
		case "$kind" in
			session) sess="$(b64dec "$a")" ;;
			window)  [ -n "$sess" ] && printf '%s\t%s\n' "$sess" "$a" ;;
		esac
	done <"$d/manifest"
done >"$parked"

if [ ! -s "$parked" ]; then
	exit 0
fi

# --- keys of everything currently alive (one tmux call) ---------------------

tmux list-windows -a -F "#{session_name}${TAB}#{window_index}" 2>/dev/null >"$live"

# --- one pass over the save file --------------------------------------------

awk -v parked="$parked" -v live="$live" '
BEGIN {
    FS = "\t"; OFS = "\t"
    while ((getline line < parked) > 0) if (line != "") p[line] = 1
    while ((getline line < live)   > 0) if (line != "") l[line] = 1
}
{
    if (($1 == "pane" || $1 == "window")) {
        key = $2 "\t" $3
        if ((key in p) && !(key in l)) next
    }
    print
}
' "$FILE" >"$work"

# --- fail-safe: never publish an empty or implausibly truncated save --------

before=$(grep -c '^pane	' "$FILE" 2>/dev/null || true)
after=$(grep -c '^pane	' "$work" 2>/dev/null || true)
: "${before:=0}" "${after:=0}"

if [ "$before" -gt 0 ] && [ "$after" -le 0 ]; then
	log_line "filter would have emptied $FILE ($before -> $after panes); left untouched"
	exit 0
fi

if [ "$after" -ne "$before" ]; then
	log_line "filtered $((before - after)) parked pane record(s) out of $FILE"
fi

cat "$work" >"$FILE"
