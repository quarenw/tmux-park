#!/usr/bin/env bash
# Restore one parked entry.
# Usage: unpark.sh <entry-id> [<new-session-name>]
set -uo pipefail

PARK_CMD="unpark"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

TAB="$(printf '\t')"
NL="$(printf '\nx')"; NL="${NL%x}"

ENTRY_ID="${1:-}"
RENAME_TO="${2:-}"
is_entry_id "$ENTRY_ID" || die "bad entry id"

ENTRIES="$(entries_dir)"
[ -d "$ENTRIES/$ENTRY_ID" ] || die "no parked entry $ENTRY_ID"

# --- mutex by rename (macOS has no flock) -----------------------------------
# Whoever wins the rename owns the entry; a concurrent unpark of the same entry
# loses the race and exits instead of producing a duplicate.
WORK="$(park_dir)/.unparking-$ENTRY_ID-$$"
if ! mv "$ENTRIES/$ENTRY_ID" "$WORK" 2>/dev/null; then
	die "entry $ENTRY_ID is already being unparked (or was just removed)"
fi
restore_entry() { [ -d "$WORK" ] && mv "$WORK" "$ENTRIES/$ENTRY_ID" 2>/dev/null; }
trap 'restore_entry' EXIT

MANIFEST="$WORK/manifest"
[ -f "$MANIFEST" ] || die "entry $ENTRY_ID has no manifest"

WARNINGS=""
note() { WARNINGS="${WARNINGS}${1}${NL}"; log_line "$1"; }

# --- manifest fields --------------------------------------------------------

meta_field() { awk -F"$TAB" -v n="$1" '$1=="meta"{print $n; exit}' "$MANIFEST"; }
KIND="$(meta_field 6)"
SRC_HOST="$(meta_field 4)"

SESSION_NAME="$(b64dec "$(awk -F"$TAB" '$1=="session"{print $2; exit}' "$MANIFEST")")"
[ -n "$SESSION_NAME" ] || die "entry $ENTRY_ID has no session name"
[ -n "$RENAME_TO" ] && SESSION_NAME="$RENAME_TO"

PORTABLE=0
if [ "$SRC_HOST" != "$(hostname)" ]; then
	PORTABLE=1
	note "entry was parked on '$SRC_HOST'; skipping program restoration"
fi

# --- helpers ----------------------------------------------------------------

# Walk up to the nearest directory that still exists.
resolve_dir() {
	local d="$1"
	[ -n "$d" ] || { printf '%s' "$HOME"; return; }
	while [ ! -d "$d" ] && [ "$d" != "/" ] && [ -n "$d" ]; do
		d="$(dirname "$d")"
	done
	[ -d "$d" ] || d="$HOME"
	printf '%s' "$d"
}

sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

default_cmd() {
	local c s
	c="$(tmux show-option -gv default-command 2>/dev/null)"
	if [ -n "$c" ]; then printf '%s' "$c"; return; fi
	s="$(tmux show-option -gv default-shell 2>/dev/null)"
	[ -n "$s" ] || s="${SHELL:-/bin/sh}"
	case "$s" in
		*/bash|*/zsh) printf '%s -l' "$s" ;;
		*) printf '%s' "$s" ;;
	esac
}

# Shell command for a pane whose captured screen should be replayed first. The
# reset sequence matters: content is captured with -e, so a pane that was inside
# nvim would otherwise leave the terminal in the alternate screen with mouse
# reporting still on.
pane_command() {
	local content="$1"
	if [ -n "$content" ] && [ -f "$content" ]; then
		printf "cat %s; printf '\\033[?1049l\\033[?1000l\\033[?1002l\\033[?1006l\\033[m'; exec %s" \
			"$(sq "$content")" "$(default_cmd)"
	fi
}

# Exact-name lookup. Resurrect uses prefix-matching targets, so 'dev' resolves
# to 'dev2'; look sessions up by exact name and then address them by id.
session_id_for() {
	local want="$1" sid name
	while IFS="$TAB" read -r sid name; do
		[ "$name" = "$want" ] && { printf '%s' "$sid"; return 0; }
	done <<EOF
$(tmux list-sessions -F "#{session_id}${TAB}#{session_name}" 2>/dev/null)
EOF
	return 1
}

next_window_index() {
	local sid="$1" max base
	base="$(tmux show-option -gv base-index 2>/dev/null)"
	[ -n "$base" ] || base=0
	max="$(tmux list-windows -t "$sid" -F '#{window_index}' 2>/dev/null | sort -n | tail -1)"
	if [ -z "$max" ]; then printf '%s' "$base"; else printf '%s' "$((max + 1))"; fi
}

# --- process restoration matcher (resurrect semantics, own implementation) ---

RESTORE_PROCS="$(get_tmux_option "$restore_processes_option" "$default_restore_processes")"
PROC_LIST="$(get_tmux_option "@resurrect-processes" "")"
DEFAULT_PROCS="$(get_tmux_option "@resurrect-default-processes" \
	"vi vim view nvim emacs man less more tail top htop irssi weechat mutt")"

should_restore_command() {
	local cmd="$1"
	[ -n "$cmd" ] || return 1
	[ "$RESTORE_PROCS" = "on" ] || return 1
	[ "$PROC_LIST" = "false" ] && return 1
	[ "$PROC_LIST" = ":all:" ] && return 0

	local proc name
	for proc in $DEFAULT_PROCS $PROC_LIST; do
		case "$proc" in
			\~*)
				name="${proc#\~}"
				case "$cmd" in *"$name"*) return 0 ;; esac
				;;
			*)
				name="${proc%%->*}"
				name="${name#\~}"
				[ "$cmd" = "$name" ] && return 0
				case "$cmd" in "$name "*) return 0 ;; esac
				;;
		esac
	done
	return 1
}

# Apply an inline 'a->b' strategy, with '*' standing for the original arguments.
resolve_command() {
	local cmd="$1" proc name repl args
	for proc in $DEFAULT_PROCS $PROC_LIST; do
		case "$proc" in
			*"->"*)
				name="${proc%%->*}"
				repl="${proc#*->}"
				if [ "$cmd" = "$name" ] || [ "${cmd%% *}" = "$name" ]; then
					args="${cmd#"$name"}"
					args="${args# }"
					printf '%s' "${repl//\*/$args}"
					return
				fi
				;;
		esac
	done
	printf '%s' "$cmd"
}

# Resurrect types the command the instant the pane exists, before the shell has
# printed a prompt. Wait for the pane's process to have no children instead.
wait_for_prompt() {
	local pane="$1" timeout pid i
	timeout="$(get_tmux_option "$restore_timeout_option" "$default_restore_timeout")"
	pid="$(tq "$pane" '#{pane_pid}')"
	[ -n "$pid" ] || return 0
	i=0
	while [ "$i" -lt "$((timeout * 10))" ]; do
		[ -z "$(pgrep -P "$pid" 2>/dev/null)" ] && return 0
		sleep 0.1
		i=$((i + 1))
	done
	return 1
}

send_command() {
	local pane="$1" cmd="$2"
	wait_for_prompt "$pane" || note "pane $pane never reached a prompt; command not sent"
	# Without `-l --`, a command that looks like a key name (Space, Enter) or
	# starts with '-' is parsed as a key or a flag rather than typed.
	tmux send-keys -t "$pane" -l -- "$cmd" 2>/dev/null || return 1
	tmux send-keys -t "$pane" Enter 2>/dev/null || return 1
}

# --- restore one window -----------------------------------------------------

restore_window() {
	local sid="$1" widx="$2" b64name="$3" b64layout="$4" auto="$5" zoomed="$6" dims="$7"
	local wname layout
	wname="$(b64dec "$b64name")"
	layout="$(b64dec "$b64layout")"

	# Pane records for this window, in saved index order.
	local panes
	panes="$(awk -F"$TAB" -v w="$widx" '$1=="pane" && $2==w {print $3"\t"$4"\t"$5"\t"$6"\t"$7"\t"$8}' \
		"$MANIFEST" | sort -n -k1,1)"
	[ -n "$panes" ] || { note "window $widx has no panes; skipped"; return 1; }

	local first_line first_cwd first_dir first_content new_wid
	first_line="$(printf '%s\n' "$panes" | head -1)"
	local p_idx p_cwd p_title p_cur p_full p_active
	IFS="$TAB" read -r p_idx p_cwd p_title p_cur p_full p_active <<EOF
$first_line
EOF
	first_cwd="$(b64dec "$p_cwd")"
	first_dir="$(resolve_dir "$first_cwd")"
	[ "$first_dir" != "$first_cwd" ] && note "window $widx pane $p_idx: '$first_cwd' is gone, using '$first_dir'"
	first_content=""
	[ -f "$WORK/panes/${widx}.${p_idx}" ] && first_content="$WORK/panes/${widx}.${p_idx}"

	local target_idx cmd
	target_idx="$(next_window_index "$sid")"
	cmd="$(pane_command "$first_content")"

	if [ -n "$cmd" ]; then
		new_wid="$(tmux new-window -d -t "$sid:$target_idx" -n "$wname" -c "$first_dir" \
			-P -F '#{window_id}' "$cmd" 2>/dev/null)"
	else
		new_wid="$(tmux new-window -d -t "$sid:$target_idx" -n "$wname" -c "$first_dir" \
			-P -F '#{window_id}' 2>/dev/null)"
	fi
	[ -n "$new_wid" ] || { note "could not create window '$wname'"; return 1; }

	finish_window "$new_wid" "$widx" "$panes" "$layout" "$auto" "$zoomed" "$dims" "$wname"
}

# Fill in the remaining panes of an already-created window and apply properties.
finish_window() {
	local new_wid="$1" widx="$2" panes="$3" layout="$4" auto="$5" zoomed="$6" dims="$7" wname="$8"
	local pane_ids first_pane last_pane
	first_pane="$(tmux list-panes -t "$new_wid" -F '#{pane_id}' | head -1)"
	pane_ids="$first_pane"
	last_pane="$first_pane"

	local n=0
	while IFS="$TAB" read -r p_idx p_cwd p_title p_cur p_full p_active; do
		[ -n "$p_idx" ] || continue
		n=$((n + 1))
		[ "$n" -eq 1 ] && continue

		local cwd dir content cmd new_pid
		cwd="$(b64dec "$p_cwd")"
		dir="$(resolve_dir "$cwd")"
		[ "$dir" != "$cwd" ] && note "window $widx pane $p_idx: '$cwd' is gone, using '$dir'"
		content=""
		[ -f "$WORK/panes/${widx}.${p_idx}" ] && content="$WORK/panes/${widx}.${p_idx}"
		cmd="$(pane_command "$content")"

		# Split the pane created last, not the window. Targeting the window splits
		# whichever pane is active -- and -d never moves the active pane -- so
		# every new pane would be inserted at index 2, reversing the pane order.
		if [ -n "$cmd" ]; then
			new_pid="$(tmux split-window -d -t "$last_pane" -c "$dir" -P -F '#{pane_id}' "$cmd" 2>/dev/null)"
		else
			new_pid="$(tmux split-window -d -t "$last_pane" -c "$dir" -P -F '#{pane_id}' 2>/dev/null)"
		fi
		if [ -z "$new_pid" ]; then
			note "window $widx: could not create pane $p_idx"
			continue
		fi
		pane_ids="$pane_ids $new_pid"
		last_pane="$new_pid"
		# Keep room available for the next split; the real layout is applied once
		# every pane exists.
		tmux select-layout -t "$new_wid" tiled 2>/dev/null || true
	done <<EOF
$panes
EOF

	# --- layout ---
	if [ -n "$layout" ]; then
		if ! tmux select-layout -t "$new_wid" "$layout" 2>/dev/null; then
			tmux select-layout -t "$new_wid" tiled 2>/dev/null || true
			note "window '$wname': saved layout did not apply (parked at $dims); used tiled"
		fi
	fi

	# --- per-pane properties, contents already replayed at creation ---
	local i=0 active_pane=""
	local ids_arr
	set -- $pane_ids
	while IFS="$TAB" read -r p_idx p_cwd p_title p_cur p_full p_active; do
		[ -n "$p_idx" ] || continue
		i=$((i + 1))
		local pid_now
		eval "pid_now=\${$i:-}"
		[ -n "$pid_now" ] || continue

		local title
		title="$(b64dec "$p_title")"
		[ -n "$title" ] && tmux select-pane -t "$pid_now" -T "$title" 2>/dev/null || true
		[ "$p_active" = "1" ] && active_pane="$pid_now"

		if [ "$PORTABLE" -eq 0 ]; then
			local full cwd dir
			full="$(b64dec "$p_full")"
			cwd="$(b64dec "$p_cwd")"
			dir="$(resolve_dir "$cwd")"
			if [ "$dir" != "$cwd" ]; then
				# Launching `nvim -S Session.vim` in the wrong directory is worse
				# than not launching it.
				[ -n "$full" ] && note "window $widx pane $p_idx: not restoring '$full' (cwd changed)"
			elif should_restore_command "$full"; then
				send_command "$pid_now" "$(resolve_command "$full")" ||
					note "window $widx pane $p_idx: could not send '$full'"
			fi
		fi
	done <<EOF
$panes
EOF

	# --- zoom is not encoded in window_layout (that is window_visible_layout) ---
	[ -n "$active_pane" ] && tmux select-pane -t "$active_pane" 2>/dev/null || true
	if [ "$zoomed" = "1" ] && [ -n "$active_pane" ]; then
		tmux resize-pane -Z -t "$active_pane" 2>/dev/null || true
	fi

	if [ "$auto" = ":" ]; then
		tmux set-option -u -t "$new_wid" automatic-rename 2>/dev/null || true
	else
		tmux set-option -t "$new_wid" automatic-rename "$auto" 2>/dev/null || true
	fi
	# Re-assert the name: creating panes can trigger an automatic rename.
	tmux rename-window -t "$new_wid" "$wname" 2>/dev/null || true

	printf '%s' "$new_wid"
	return 0
}

# --- main -------------------------------------------------------------------

TARGET_SID="$(session_id_for "$SESSION_NAME" || true)"
CREATED_SESSION=0

if [ -z "$TARGET_SID" ]; then
	first_dir="$(resolve_dir "$(b64dec "$(awk -F"$TAB" '$1=="pane"{print $4; exit}' "$MANIFEST")")")"
	TARGET_SID="$(tmux new-session -d -s "$SESSION_NAME" -c "$first_dir" \
		-P -F '#{session_id}' 2>/dev/null)"
	[ -n "$TARGET_SID" ] || die "could not create session '$SESSION_NAME'"
	CREATED_SESSION=1
	PLACEHOLDER_WID="$(tmux list-windows -t "$TARGET_SID" -F '#{window_id}' | head -1)"
fi

RESTORED=0
while IFS="$TAB" read -r kind widx b64name b64layout auto zoomed dims wactive; do
	[ "$kind" = "window" ] || continue
	if restore_window "$TARGET_SID" "$widx" "$b64name" "$b64layout" "$auto" "$zoomed" "$dims" >/dev/null; then
		RESTORED=$((RESTORED + 1))
	fi
done <<EOF
$(grep "^window${TAB}" "$MANIFEST")
EOF

# Drop the empty shell new-session created before the real windows existed.
if [ "$CREATED_SESSION" -eq 1 ] && [ "$RESTORED" -gt 0 ] && [ -n "${PLACEHOLDER_WID:-}" ]; then
	tmux kill-window -t "$PLACEHOLDER_WID" 2>/dev/null || true
fi

if [ "$RESTORED" -eq 0 ]; then
	[ "$CREATED_SESSION" -eq 1 ] && tmux kill-session -t "$TARGET_SID" 2>/dev/null
	die "nothing could be restored from $ENTRY_ID"
fi

# --- commit: the entry is consumed only once the restore succeeded ----------

trap - EXIT
rm -rf "$WORK"
log_line "unparked $ENTRY_ID -> session '$SESSION_NAME', $RESTORED window(s)"

if [ -n "$WARNINGS" ]; then
	msg "unparked '$SESSION_NAME' ($RESTORED windows) with warnings - see $(park_log)"
else
	msg "unparked '$SESSION_NAME' ($RESTORED windows)"
fi
