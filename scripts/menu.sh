#!/usr/bin/env bash
# Top-level park menu. Runs INSIDE a display-popup and only dispatches; the
# actual work is handed to `run-shell -b` so it survives the popup closing.
set -uo pipefail

PARK_CMD="menu"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

# The window id is captured by the caller: inside a popup, #{window_id} would
# resolve against the popup's own client rather than the window the user was
# looking at. Only the window id is passed -- a session id ("$3") cannot survive
# a tmux command string, so the session is derived from the window here.
WID="${1:-}"
is_window_id "$WID" || WID=""
SID=""
[ -n "$WID" ] && SID="$(session_id_of_window "$WID")"

count=0
if [ -d "$(entries_dir)" ]; then
	for d in "$(entries_dir)"/*; do [ -d "$d" ] && count=$((count + 1)); done
fi

choice=""
if command -v fzf >/dev/null 2>&1; then
	fzf_opts=(--height=100% --border --reverse)
	vim_mode="$(get_tmux_option "$vim_mode_option" "$default_vim_mode")"

	if [ "$vim_mode" = "on" ] && fzf_supports_disabled; then
		mode_file="$(mktemp "${TMPDIR:-/tmp}/tmux-park-mode.XXXXXXXX")"
		rm -f "$mode_file"
		trap 'rm -f "$mode_file"' EXIT INT TERM HUP

		keys="j,k,h,l,g,G,q,i,a,/"
		fzf_opts+=(
			--disabled
			--prompt='park > '
			--header=$'tmux-park — parking KILLS the processes, it does not suspend them\nj/k move    i find    enter select    esc cancel'
			--bind 'j:down,k:up,h:ignore,l:ignore,g:first,G:last,ctrl-d:half-page-down,ctrl-u:half-page-up,ctrl-f:page-down,ctrl-b:page-up,q:abort'
			--bind "i:enable-search+unbind($keys)+change-prompt(park [find] > )+execute-silent(touch '$mode_file')"
			--bind "a:enable-search+unbind($keys)+change-prompt(park [find] > )+execute-silent(touch '$mode_file')"
			--bind "/:enable-search+unbind($keys)+change-prompt(park [find] > )+execute-silent(touch '$mode_file')"
		)
		if fzf_supports_transform; then
			fzf_opts+=(--bind "esc:transform:if [ -f '$mode_file' ]; then rm -f '$mode_file'; echo \"disable-search+rebind($keys)+change-prompt(park > )\"; else echo \"abort\"; fi")
		else
			fzf_opts+=(--bind "esc:disable-search+rebind($keys)+change-prompt(park > )")
		fi
	else
		fzf_opts+=(
			--prompt='park > '
			--header='tmux-park — parking KILLS the processes, it does not suspend them'
		)
	fi

	choice="$(printf '%s\n' \
		"park this window" \
		"park this session" \
		"browse parked ($count)" \
		"doctor" |
		fzf "${fzf_opts[@]}")" || true
else
	printf '\n  tmux-park\n'
	printf '  parking KILLS the processes; it does not suspend them\n\n'
	printf '    1) park this window\n'
	printf '    2) park this session\n'
	printf '    3) browse parked (%s)\n' "$count"
	printf '    4) doctor\n\n  > '
	IFS= read -r n
	case "$n" in
		1) choice="park this window" ;;
		2) choice="park this session" ;;
		3) choice="browse parked" ;;
		4) choice="doctor" ;;
	esac
fi

case "$choice" in
"park this window"*)
	[ -n "$WID" ] && tmux run-shell -b "'$CURRENT_DIR/park_window.sh' '$WID'"
	;;
"park this session"*)
	# Pass the window id; park_session.sh resolves it to the session.
	[ -n "$WID" ] && tmux run-shell -b "'$CURRENT_DIR/park_session.sh' '$WID'"
	;;
"browse parked"*)
	# Re-open as its own popup after this one closes.
	tmux run-shell -b "tmux display-popup -E -w 90% -h 80% \"'$CURRENT_DIR/list.sh'\""
	;;
"doctor"*)
	clear 2>/dev/null || true
	"$CURRENT_DIR/doctor.sh"
	printf '\n  (press enter) '
	IFS= read -r _
	;;
esac
