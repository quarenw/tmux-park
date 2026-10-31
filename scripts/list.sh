#!/usr/bin/env bash
# Parked-entry browser. Runs INSIDE a display-popup.
#
# The popup only selects. Every action is dispatched with `run-shell -b` so it
# executes as a child of the tmux server: panes are not updated while a popup is
# open, and unparking from inside one can SIGHUP the script mid-restore.
#
# Usage: list.sh              interactive picker
#        list.sh --preview <entry-id>
#        list.sh --plain      one summary line per entry, for scripts
set -uo pipefail

PARK_CMD="list"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

TAB="$(printf '\t')"
ENTRIES="$(entries_dir)"

# Untrusted text (session/window names, pane titles) is rendered only into this
# process's stdout, never into a tmux command string. Strip control characters
# so a captured escape sequence cannot reprogram the terminal.
clean() { tr -d '\000-\010\013\014\016-\037'; }

human_age() {
	local secs="$1"
	if   [ "$secs" -lt 3600 ];  then printf '%dm' "$((secs / 60))"
	elif [ "$secs" -lt 86400 ]; then printf '%dh' "$((secs / 3600))"
	else                             printf '%dd' "$((secs / 86400))"
	fi
}

entry_line() {
	local d="$1" id
	id="$(basename "$d")"
	[ -f "$d/manifest" ] || return 1

	local epoch kind sess nwin npane age size
	epoch="$(awk -F"$TAB" '$1=="meta"{print $3; exit}' "$d/manifest")"
	kind="$(awk -F"$TAB"  '$1=="meta"{print $6; exit}' "$d/manifest")"
	sess="$(b64dec "$(awk -F"$TAB" '$1=="session"{print $2; exit}' "$d/manifest")")"
	nwin="$(grep -c "^window${TAB}" "$d/manifest" 2>/dev/null || true)"
	npane="$(grep -c "^pane${TAB}" "$d/manifest" 2>/dev/null || true)"
	age="$(human_age "$(( $(date '+%s') - ${epoch:-0} ))")"
	size="$(du -sk "$d" 2>/dev/null | cut -f1)"

	printf '%s\t%-8s %-4s %-24s %2s win  %3s panes  %5sK\n' \
		"$id" "$kind" "$age" "$sess" "$nwin" "$npane" "${size:-0}" | clean
}

preview() {
	local id="$1" d="$ENTRIES/$1"
	[ -f "$d/manifest" ] || { printf 'entry is gone\n'; return; }

	local epoch host kind sess base pbase
	epoch="$(awk -F"$TAB" '$1=="meta"{print $3; exit}' "$d/manifest")"
	host="$(awk -F"$TAB"  '$1=="meta"{print $4; exit}' "$d/manifest")"
	kind="$(awk -F"$TAB"  '$1=="meta"{print $6; exit}' "$d/manifest")"
	sess="$(b64dec "$(awk -F"$TAB" '$1=="session"{print $2; exit}' "$d/manifest")")"

	{
		printf 'session : %s\n' "$sess"
		printf 'kind    : %s\n' "$kind"
		printf 'parked  : %s  on %s\n' \
			"$(fmt_epoch "${epoch:-0}")" "$host"
		[ "$host" != "$(hostname)" ] && printf 'NOTE    : parked on another host; programs will not be relaunched\n'
		if session_exists "$sess"; then
			printf 'NOTE    : a session named "%s" already exists; windows will be appended to it\n' "$sess"
		fi
		printf '\n'

		local widx b64name auto zoomed dims wname
		while IFS="$TAB" read -r kindf widx b64name _layout auto zoomed dims _act; do
			[ "$kindf" = "window" ] || continue
			wname="$(b64dec "$b64name")"
			printf '  [%s] %s%s\n' "$widx" "$wname" \
				"$([ "$zoomed" = "1" ] && printf ' (zoomed)')"
			awk -F"$TAB" -v w="$widx" '$1=="pane" && $2==w {print $3"\t"$4"\t"$7}' "$d/manifest" |
			while IFS="$TAB" read -r pidx b64cwd b64full; do
				local cwd full mark
				cwd="$(b64dec "$b64cwd")"
				full="$(b64dec "$b64full")"
				mark=' '
				[ -d "$cwd" ] || mark='!'
				printf '      %s%s  %s\n' "$mark" "$pidx" "${cwd/#$HOME/\~}"
				[ -n "$full" ] && printf '           $ %s\n' "$full"
			done
		done <"$d/manifest"

		printf '\n  ! = directory no longer exists\n'
	} | clean
}

session_exists() {
	local want="$1" name
	while IFS= read -r name; do
		[ "$name" = "$want" ] && return 0
	done <<EOF
$(tmux list-sessions -F '#{session_name}' 2>/dev/null)
EOF
	return 1
}

all_lines() {
	local d found=0
	for d in "$ENTRIES"/*; do
		[ -d "$d" ] || continue
		entry_line "$d" && found=1
	done
	[ "$found" -eq 1 ]
}

# --- modes ------------------------------------------------------------------

case "${1:-}" in
--preview)
	preview "${2:-}"
	exit 0
	;;
--plain)
	all_lines
	exit $?
	;;
esac

if ! all_lines >/dev/null 2>&1; then
	printf '\n  Nothing is parked.\n\n  Park the current window or session from the park menu.\n\n'
	printf '  (press enter) '
	IFS= read -r _
	exit 0
fi

# --- picker -----------------------------------------------------------------

if command -v fzf >/dev/null 2>&1; then
	fzf_opts=(
		--delimiter="$TAB" --with-nth=2..
		--height=100% --border --reverse
		--preview="'$CURRENT_DIR/list.sh' --preview {1}"
		--preview-window=right:55%:wrap
		--expect=ctrl-d,ctrl-n
	)
	vim_mode="$(get_tmux_option "$vim_mode_option" "$default_vim_mode")"

	if [ "$vim_mode" = "on" ] && fzf_supports_disabled; then
		mode_file="$(mktemp "${TMPDIR:-/tmp}/tmux-park-mode.XXXXXXXX")"
		rm -f "$mode_file"
		trap 'rm -f "$mode_file"' EXIT INT TERM HUP

		keys="j,k,h,l,g,G,J,K,q,i,a,/"
		fzf_opts+=(
			--disabled
			--prompt='unpark > '
			--header=$'j/k move    i find    enter unpark    ctrl-n new session    ctrl-d delete    esc cancel'
			--bind 'j:down,k:up,h:ignore,l:ignore,g:first,G:last,J:preview-down,K:preview-up,ctrl-e:preview-down,ctrl-y:preview-up,ctrl-u:half-page-up,ctrl-f:page-down,ctrl-b:page-up,q:abort'
			--bind "i:enable-search+unbind($keys)+change-prompt(unpark [find] > )+execute-silent(touch '$mode_file')"
			--bind "a:enable-search+unbind($keys)+change-prompt(unpark [find] > )+execute-silent(touch '$mode_file')"
			--bind "/:enable-search+unbind($keys)+change-prompt(unpark [find] > )+execute-silent(touch '$mode_file')"
		)
		if fzf_supports_transform; then
			fzf_opts+=(--bind "esc:transform:if [ -f '$mode_file' ]; then rm -f '$mode_file'; echo \"disable-search+rebind($keys)+change-prompt(unpark > )\"; else echo \"abort\"; fi")
		else
			fzf_opts+=(--bind "esc:disable-search+rebind($keys)+change-prompt(unpark > )")
		fi
	else
		fzf_opts+=(
			--prompt='unpark > '
			--header=$'enter unpark    ctrl-n unpark as new session    ctrl-d delete    esc cancel'
		)
	fi

	sel="$(all_lines | sort -r | fzf "${fzf_opts[@]}")" || true
	key="$(printf '%s\n' "$sel" | head -1)"
	line="$(printf '%s\n' "$sel" | sed -n '2p')"
	id="${line%%$TAB*}"
else
	# display-menu cannot be used here (it renders in the client, not the popup),
	# so fall back to a numbered prompt.
	printf '\n  Parked entries:\n\n'
	all_lines | sort -r | nl -w3 -s'  ' | cut -c1-200 | sed 's/	/ /'
	printf '\n  Number to unpark (or blank to cancel): '
	IFS= read -r n
	[ -n "$n" ] || exit 0
	line="$(all_lines | sort -r | sed -n "${n}p")"
	id="${line%%$TAB*}"
	key=""
fi

[ -n "${id:-}" ] || exit 0
is_entry_id "$id" || exit 0

case "$key" in
ctrl-d)
	printf '\n  Delete parked entry %s permanently? Type YES: ' "$id"
	IFS= read -r a
	[ "$a" = "YES" ] && tmux run-shell -b "'$CURRENT_DIR/delete.sh' '$id'"
	;;
ctrl-n)
	printf '\n  New session name: '
	IFS= read -r newname
	if [ -n "$newname" ]; then
		# Written to a file rather than interpolated: session names are untrusted
		# text and run-shell expands its argument as a tmux format.
		nf="$(mktemp "${TMPDIR:-/tmp}/tmux-park-name.XXXXXXXX")"
		printf '%s' "$newname" >"$nf"
		tmux run-shell -b "'$CURRENT_DIR/unpark.sh' '$id' \"\$(cat '$nf'; rm -f '$nf')\""
	fi
	;;
*)
	tmux run-shell -b "'$CURRENT_DIR/unpark.sh' '$id'"
	;;
esac
