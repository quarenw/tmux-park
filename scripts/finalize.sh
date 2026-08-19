#!/usr/bin/env bash
# Second half of a park: kill the target, then patch resurrect's save file.
# Runs via `run-shell -b` (a child of the tmux server) so it survives the death
# of the window/session it is killing.
# Usage: finalize.sh <window|session> <id> <entry-id>
set -uo pipefail

PARK_CMD="finalize"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

KIND="${1:-}"
TARGET="${2:-}"
ENTRY_ID="${3:-}"

is_entry_id "$ENTRY_ID" || die "internal error: bad entry id"

case "$KIND" in
window)
	is_window_id "$TARGET" || die "internal error: bad window id"
	label="$(tq "$TARGET" '#{session_name}'):$(tq "$TARGET" '#{window_index}')"
	if ! tmux kill-window -t "$TARGET" 2>/dev/null; then
		warn "park entry $ENTRY_ID was saved but the window could not be killed"
		exit 1
	fi
	;;
session)
	is_session_id "$TARGET" || die "internal error: bad session id"
	label="$(tq "$TARGET" '#{session_name}')"

	# Relocate every attached client first. detach-on-destroy is on by default,
	# so killing an attached session drops the user out of tmux entirely.
	other=""
	while IFS= read -r sid; do
		[ "$sid" = "$TARGET" ] && continue
		other="$sid"
		break
	done <<EOF
$(tmux list-sessions -F '#{session_id}' 2>/dev/null)
EOF

	if [ -n "$other" ]; then
		while IFS= read -r client; do
			[ -n "$client" ] || continue
			tmux switch-client -c "$client" -t "$other" 2>/dev/null || true
		done <<EOF
$(tmux list-clients -t "$TARGET" -F '#{client_name}' 2>/dev/null)
EOF
	fi

	if ! tmux kill-session -t "$TARGET" 2>/dev/null; then
		warn "park entry $ENTRY_ID was saved but the session could not be killed"
		exit 1
	fi
	;;
*)
	die "internal error: unknown finalize kind '$KIND'"
	;;
esac

log_line "killed $KIND $label (entry $ENTRY_ID)"

# Bring resurrect's current save into line with the post-park world. Deliberately
# NOT by calling resurrect's save.sh: its save path is stamped to the second and
# save_all does a truncating write followed by `cmp`/`rm`, so two saves in the
# same second delete the file `last` points at.
if [ "$(get_tmux_option "$patch_last_option" "$default_patch_last")" = "on" ]; then
	"$CURRENT_DIR/patch_last.sh" || warn "could not patch resurrect's save file"
fi

msg "parked $KIND '$label' (entry $ENTRY_ID)"
