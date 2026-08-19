#!/usr/bin/env bash
# Park a single window: capture it to the store, then kill it.
# Usage: park_window.sh [--force] [<window-id>]     (default: current window)
set -uo pipefail

PARK_CMD="park-window"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"
. "$CURRENT_DIR/capture.sh"

FORCE=0
if [ "${1:-}" = "--force" ]; then FORCE=1; shift; fi

WID="${1:-}"
[ -n "$WID" ] || WID="$(tmux display-message -p '#{window_id}')"
is_window_id "$WID" || die "internal error: bad window id"

SESSION_NAME="$(tq "$WID" '#{session_name}')"
WINDOW_NAME="$(tq "$WID" '#{window_name}')"
WINDOW_INDEX="$(tq "$WID" '#{window_index}')"
SID="$(tq "$WID" '#{session_id}')"

# --- refusals: states that cannot be faithfully represented -----------------

LINKED="$(tq "$WID" '#{window_linked_sessions}')"
if [ "${LINKED:-1}" -gt 1 ]; then
	die "window is linked into $LINKED sessions; kill-window would remove it from all of them. Use unlink-window first."
fi

if [ "$(tq "$SID" '#{session_grouped}')" = "1" ]; then
	die "session '$SESSION_NAME' is part of a session group; parking grouped sessions is unsupported."
fi

if [ "$(tq "$SID" '#{session_windows}')" = "1" ]; then
	die "'$SESSION_NAME' has only this window; killing it would destroy the session. Park the session instead."
fi

ensure_store || die "cannot create park store at $(park_dir)"

# --- busy check -------------------------------------------------------------

CONFIRM="$(get_tmux_option "$confirm_option" "$default_confirm")"
check_panes_busy "$WID"

if [ "$REFUSE_COUNT" -gt 0 ] && [ "$FORCE" -eq 0 ]; then
	log_line "refused: protected commands in $SESSION_NAME:$WINDOW_INDEX"$'\n'"$REFUSE_REPORT"
	die "refusing to park: $REFUSE_COUNT pane(s) run a protected command (@park-refuse-commands). Use the force option to override."
fi

if [ "$FORCE" -eq 0 ] && { [ "$CONFIRM" = "always" ] ||
	{ [ "$CONFIRM" = "busy" ] && [ "$BUSY_COUNT" -gt 0 ]; }; }; then
	summary="$(mktemp "$(staging_dir)/confirm.XXXXXXXX")" || die "cannot write to $(staging_dir)"
	{
		printf 'Park window  %s:%s  "%s"\n\n' "$SESSION_NAME" "$WINDOW_INDEX" "$WINDOW_NAME"
		printf 'This KILLS the processes below. It does not suspend them.\n'
		printf 'Unsaved work in these panes will be lost.\n\n'
		if [ "$BUSY_COUNT" -gt 0 ]; then
			printf 'Busy panes:\n%s\n' "$BUSY_REPORT"
		else
			printf 'All panes are idle shells.\n\n'
		fi
	} >"$summary"
	# The popup only asks. The park itself is relaunched via run-shell -b so it
	# runs as a child of the tmux server and survives the popup closing.
	tmux display-popup -E -w 84 -h 22 \
		"'$CURRENT_DIR/confirm.sh' '$summary' '$CURRENT_DIR/park_window.sh' '$WID'"
	exit 0
fi

# --- staged commit: the kill is the last irreversible act -------------------

STAGE="$(mktemp -d "$(staging_dir)/XXXXXXXX")" || die "cannot create staging dir"
cleanup() { [ -n "${STAGE:-}" ] && rm -rf "$STAGE"; }
trap cleanup EXIT

write_meta "$STAGE" "window" || die "failed to write manifest"
write_session_record "$STAGE" "$SID" || die "failed to write session record"

PANE_COUNT="$(capture_window "$STAGE" "$WID")"
if [ -z "$PANE_COUNT" ]; then
	die "capture failed for $SESSION_NAME:$WINDOW_INDEX; window left running"
fi

snapshot_resurrect_last "$STAGE"

if ! verify_manifest "$STAGE" 1 "$PANE_COUNT"; then
	die "manifest verification failed; window left running"
fi

ENTRY_ID="$(new_entry_id)"
sync
if ! mv "$STAGE" "$(entries_dir)/$ENTRY_ID"; then
	die "could not commit park entry; window left running"
fi
STAGE=""
trap - EXIT
sync

log_line "parked window $SESSION_NAME:$WINDOW_INDEX ($WINDOW_NAME), $PANE_COUNT panes -> $ENTRY_ID"

# Delegate the kill so that parking the window we are running inside cannot
# SIGHUP this script before the resurrect save file is patched.
tmux run-shell -b "'$CURRENT_DIR/finalize.sh' window '$WID' '$ENTRY_ID'"
