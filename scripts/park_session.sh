#!/usr/bin/env bash
# Park an entire session: capture every window, then kill the session.
# Usage: park_session.sh [--force] [<session-id>]   (default: current session)
set -uo pipefail

PARK_CMD="park-session"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"
. "$CURRENT_DIR/capture.sh"

FORCE=0
if [ "${1:-}" = "--force" ]; then FORCE=1; shift; fi

# Accepts a window id ("@13"), a session id ("$3"), or nothing (current session).
# Callers that route through a tmux command string must pass a WINDOW id: a '$'
# does not survive /bin/sh in a double-quoted context.
TARGET_ARG="${1:-}"
if [ -z "$TARGET_ARG" ]; then
	SID="$(tmux display-message -p '#{session_id}')"
elif is_window_id "$TARGET_ARG"; then
	SID="$(session_id_of_window "$TARGET_ARG")"
else
	SID="$TARGET_ARG"
fi
is_session_id "$SID" || die "internal error: bad session id"

SESSION_NAME="$(tq "$SID" '#{session_name}')"

# --- refusals ---------------------------------------------------------------

if [ "$(tq "$SID" '#{session_grouped}')" = "1" ]; then
	die "'$SESSION_NAME' is part of a session group; parking grouped sessions is unsupported."
fi

if [ "$(tmux list-sessions -F '#{session_id}' | wc -l | tr -d ' ')" -le 1 ]; then
	die "refusing to park your only session."
fi

for wid in $(tmux list-windows -t "$SID" -F '#{window_id}'); do
	linked="$(tq "$wid" '#{window_linked_sessions}')"
	if [ "${linked:-1}" -gt 1 ]; then
		die "window $(tq "$wid" '#{window_index}') is linked into $linked sessions; unlink it before parking."
	fi
done

ensure_store || die "cannot create park store at $(park_dir)"

# --- busy check across every window ----------------------------------------

CONFIRM="$(get_tmux_option "$confirm_option" "$default_confirm")"
ALL_BUSY=""
ALL_BUSY_COUNT=0
ALL_REFUSE=""
ALL_REFUSE_COUNT=0

for wid in $(tmux list-windows -t "$SID" -F '#{window_id}'); do
	check_panes_busy "$wid"
	widx="$(tq "$wid" '#{window_index}')"
	wname="$(tq "$wid" '#{window_name}')"
	if [ "$BUSY_COUNT" -gt 0 ]; then
		ALL_BUSY="${ALL_BUSY}window ${widx} (${wname}):"$'\n'"${BUSY_REPORT}"
		ALL_BUSY_COUNT=$((ALL_BUSY_COUNT + BUSY_COUNT))
	fi
	if [ "$REFUSE_COUNT" -gt 0 ]; then
		ALL_REFUSE="${ALL_REFUSE}window ${widx} (${wname}):"$'\n'"${REFUSE_REPORT}"
		ALL_REFUSE_COUNT=$((ALL_REFUSE_COUNT + REFUSE_COUNT))
	fi
done

if [ "$ALL_REFUSE_COUNT" -gt 0 ] && [ "$FORCE" -eq 0 ]; then
	log_line "refused: protected commands in $SESSION_NAME"$'\n'"$ALL_REFUSE"
	die "refusing to park '$SESSION_NAME': $ALL_REFUSE_COUNT pane(s) run a protected command (@park-refuse-commands). Use the force option to override."
fi

if [ "$FORCE" -eq 0 ] && { [ "$CONFIRM" = "always" ] ||
	{ [ "$CONFIRM" = "busy" ] && [ "$ALL_BUSY_COUNT" -gt 0 ]; }; }; then
	summary="$(mktemp "$(staging_dir)/confirm.XXXXXXXX")" || die "cannot write to $(staging_dir)"
	{
		printf 'Park session  "%s"  (%s windows)\n\n' \
			"$SESSION_NAME" "$(tq "$SID" '#{session_windows}')"
		printf 'This KILLS the processes below. It does not suspend them.\n'
		printf 'Unsaved work in these panes will be lost.\n\n'
		if [ "$ALL_BUSY_COUNT" -gt 0 ]; then
			printf 'Busy panes:\n%s\n' "$ALL_BUSY"
		else
			printf 'All panes are idle shells.\n\n'
		fi
	} >"$summary"
	# Hand back a window id, not the session id: the round trip goes through two
	# more tmux command strings and a '$' does not survive them reliably.
	rep_wid="$(tmux list-windows -t "$SID" -F '#{window_id}' | head -1)"
	tmux display-popup -E -w 84 -h 24 \
		"'$CURRENT_DIR/confirm.sh' '$summary' '$CURRENT_DIR/park_session.sh' '$rep_wid'"
	exit 0
fi

# --- staged commit ----------------------------------------------------------

STAGE="$(mktemp -d "$(staging_dir)/XXXXXXXX")" || die "cannot create staging dir"
cleanup() { [ -n "${STAGE:-}" ] && rm -rf "$STAGE"; }
trap cleanup EXIT

write_meta "$STAGE" "session" || die "failed to write manifest"
write_session_record "$STAGE" "$SID" || die "failed to write session record"

WIN_COUNT=0
PANE_TOTAL=0
for wid in $(tmux list-windows -t "$SID" -F '#{window_id}'); do
	n="$(capture_window "$STAGE" "$wid")"
	if [ -z "$n" ]; then
		die "capture failed for window $(tq "$wid" '#{window_index}'); session left running"
	fi
	WIN_COUNT=$((WIN_COUNT + 1))
	PANE_TOTAL=$((PANE_TOTAL + n))
done

[ "$WIN_COUNT" -gt 0 ] || die "no windows captured; session left running"

snapshot_resurrect_last "$STAGE"

if ! verify_manifest "$STAGE" "$WIN_COUNT" "$PANE_TOTAL"; then
	die "manifest verification failed; session left running"
fi

ENTRY_ID="$(new_entry_id)"
sync
if ! mv "$STAGE" "$(entries_dir)/$ENTRY_ID"; then
	die "could not commit park entry; session left running"
fi
STAGE=""
trap - EXIT
sync

log_line "parked session $SESSION_NAME, $WIN_COUNT windows / $PANE_TOTAL panes -> $ENTRY_ID"

# finalize.sh relocates attached clients before killing: detach-on-destroy is
# on, so killing the attached session would otherwise eject the user from tmux.
tmux run-shell -b "'$CURRENT_DIR/finalize.sh' session '$SID' '$ENTRY_ID'"
