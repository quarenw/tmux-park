#!/usr/bin/env bash
# tmux-park — suspend windows and sessions to disk, restore them on demand.
set -uo pipefail

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$CURRENT_DIR/scripts"

# shellcheck source=scripts/helpers.sh
. "$SCRIPTS_DIR/helpers.sh"

# --- resurrect save filter --------------------------------------------------
#
# @resurrect-hook-post-save-layout runs at save.sh:246, after the save file is
# fully written and before the files_differ/symlink decision. Filtering there
# covers every save — manual and continuum-driven — without park ever invoking
# resurrect's save.sh, which would be unsafe: its save path is stamped to the
# second and save_all truncates then `cmp`s, so two saves in one second delete
# the file `last` points at.
#
# The hook holds a single command and is run through `eval`, so any existing
# value is preserved and re-run by the wrapper rather than clobbered.
install_resurrect_hook() {
	[ "$(get_tmux_option "$install_hook_option" "$default_install_hook")" = "on" ] || return 0

	# Nothing to coexist with. Checking the installed script on disk (not just the
	# published option) means this works whatever order TPM loads plugins in, and
	# leaves a resurrect-less setup completely untouched.
	resurrect_installed || return 0

	local hook_opt="@resurrect-hook-post-save-layout"
	local wrapper="$SCRIPTS_DIR/hook_post_save_layout.sh"
	local current
	current="$(tmux show-option -gqv "$hook_opt")"

	# Exactly ours already. TPM re-sources on every config reload; stay idempotent.
	[ "$current" = "$wrapper" ] && return 0

	case "$current" in
		*"$hook_marker"*)
			# Ours, but not in the canonical form -- an older install that appended
			# a marker comment (which ate the save-file argument), or a moved
			# checkout. Rewrite in place and keep the chained hook we already saved.
			tmux set-option -g "$hook_opt" "$wrapper"
			return 0
			;;
	esac

	# Preserve whatever was there (possibly nothing) for the wrapper to chain to.
	tmux set-option -gq "$saved_hook_option" "$current"
	tmux set-option -g "$hook_opt" "$wrapper"
}

# --- key bindings -----------------------------------------------------------
# Nothing is bound unless the user sets the corresponding option.

# Prints the command currently bound to a prefix key, empty if unbound.
current_binding() {
	local key="$1"
	tmux list-keys -T prefix 2>/dev/null | awk -v k="$key" '
		{
			for (i = 1; i < NF; i++)
				if ($i == "prefix") {
					if ($(i + 1) == k) { $1 = $2 = $3 = $4 = ""; print; }
					break
				}
		}'
}

bind_if_set() {
	local option="$1" command="$2"
	local key existing
	key="$(get_tmux_option "$option" "")"
	[ -n "$key" ] || return 0

	existing="$(current_binding "$key")"
	if [ -n "$existing" ]; then
		# Bound already. Rebind only if it is one of ours -- otherwise a config
		# reload could never update park's own binding after an upgrade -- and
		# never touch a key that belongs to the user or another plugin.
		case "$existing" in
			*"$SCRIPTS_DIR"*) ;;
			*) return 0 ;;
		esac
	fi
	tmux bind-key "$key" run-shell -b "$command"
}

set_bindings() {
	# #{window_id} is resolved by tmux against the client that pressed the key,
	# before the popup exists.
	#
	# Only window ids ("@13") are ever interpolated. run-shell hands the string to
	# /bin/sh, and a session id ("$3") in a double-quoted context -- which the
	# nested quoting of display-popup forces -- would be expanded as a positional
	# parameter and silently become "". park_session.sh resolves window->session.
	bind_if_set "$menu_key_option" \
		"tmux display-popup -E -w 70 -h 14 \"'$SCRIPTS_DIR/menu.sh' '#{window_id}'\""
	bind_if_set "$list_key_option" \
		"tmux display-popup -E -w 90% -h 80% \"'$SCRIPTS_DIR/list.sh'\""
	bind_if_set "$window_key_option" \
		"'$SCRIPTS_DIR/park_window.sh' '#{window_id}'"
	bind_if_set "$session_key_option" \
		"'$SCRIPTS_DIR/park_session.sh' '#{window_id}'"
}

# --- published interface for other plugins/scripts --------------------------

set_script_path_options() {
	tmux set-option -gq "@park-park-window-script-path"  "$SCRIPTS_DIR/park_window.sh"
	tmux set-option -gq "@park-park-session-script-path" "$SCRIPTS_DIR/park_session.sh"
	tmux set-option -gq "@park-unpark-script-path"       "$SCRIPTS_DIR/unpark.sh"
	tmux set-option -gq "@park-list-script-path"         "$SCRIPTS_DIR/list.sh"
	tmux set-option -gq "@park-doctor-script-path"       "$SCRIPTS_DIR/doctor.sh"
}

main() {
	if ! tmux_version_ok; then
		tmux display-message "tmux-park needs tmux 2.4 or newer" || true
		return 0
	fi
	chmod +x "$SCRIPTS_DIR"/*.sh 2>/dev/null || true
	ensure_store || true
	set_script_path_options
	install_resurrect_hook
	set_bindings
}
main
