#!/usr/bin/env bash
# Bring resurrect's `last` into line with the post-park world.
#
# Writes a park-authored save file next to resurrect's own and swaps the symlink
# atomically. `ln -fs` unlinks before linking, leaving a window where `last` does
# not exist at all; `ln -s` to a temporary name followed by `mv -f` is a single
# rename(2).
set -uo pipefail

PARK_CMD="patch-last"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

resurrect_installed || exit 0

RDIR="$(resurrect_dir)"
LAST="$RDIR/last"
[ -d "$RDIR" ] || exit 0

if [ ! -e "$LAST" ]; then
	# Dangling or absent; doctor.sh handles repair, nothing to patch here.
	[ -L "$LAST" ] && log_line "resurrect 'last' is a dangling symlink; run doctor"
	exit 0
fi

SRC="$(resolve_link "$LAST")"
[ -f "$SRC" ] || exit 0

NEW="$RDIR/tmux_resurrect_$(date '+%Y%m%dT%H%M%S')-park.txt"
TMP="$NEW.tmp.$$"

cp "$SRC" "$TMP" || { rm -f "$TMP"; exit 1; }
"$CURRENT_DIR/filter_save.sh" "$TMP" || { rm -f "$TMP"; exit 1; }

if cmp -s "$TMP" "$SRC"; then
	# Nothing was stripped; leave resurrect's rotation alone.
	rm -f "$TMP"
	exit 0
fi

mv -f "$TMP" "$NEW" || { rm -f "$TMP"; exit 1; }
sync

LINK_TMP="$RDIR/.last.park.$$"
if ln -s "$(basename "$NEW")" "$LINK_TMP" && mv -f "$LINK_TMP" "$LAST"; then
	log_line "resurrect 'last' -> $(basename "$NEW")"
else
	rm -f "$LINK_TMP"
	exit 1
fi
