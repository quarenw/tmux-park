# tmux-park capture library. Sourced by park_window.sh / park_session.sh.
#
# Manifest is TAB-delimited; every free-text field is single-line base64.
# Record shapes:
#   meta     1 <epoch> <hostname> <tmux_version> <window|session> <base_index> <pane_base_index>
#   session  <b64 name> <b64 active_window_name> <b64 alternate_window_name>
#   window   <idx> <b64 name> <b64 layout> <auto_rename> <zoomed> <WxH> <active>
#   pane     <win_idx> <pane_idx> <b64 cwd> <b64 title> <b64 cur_cmd> <b64 full_cmd> <active>

TAB="$(printf '\t')"

new_entry_id() {
	local rnd
	rnd="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
	[ ${#rnd} -eq 8 ] || rnd="$(printf '%08x' $$)"
	printf '%s-%s' "$(date '+%Y%m%dT%H%M%S')" "$rnd"
}

# Exact ppid match. Resurrect's `grep "^${PANE_PID}"` also matches ppid 1234
# when the pane pid is 123; don't inherit that.
pane_full_command() {
	ps -ax -o ppid=,args= 2>/dev/null |
		awk -v p="$1" '$1 == p { $1 = ""; sub(/^[ \t]+/, ""); print; exit }'
}

# --- busy detection --------------------------------------------------------
# Populated by check_panes_busy(): a human-readable summary of what would die.
BUSY_REPORT=""
BUSY_COUNT=0
REFUSE_REPORT=""
REFUSE_COUNT=0

check_panes_busy() {
	local wid="$1"
	local safe refuse pane_id idx cmd pid cwd
	safe=" $(get_tmux_option "$safe_commands_option" "$default_safe_commands") "
	refuse=" $(get_tmux_option "$refuse_commands_option" "$default_refuse_commands") "

	BUSY_REPORT=""; BUSY_COUNT=0; REFUSE_REPORT=""; REFUSE_COUNT=0

	for pane_id in $(tmux list-panes -t "$wid" -F '#{pane_id}' 2>/dev/null); do
		idx="$(tq "$pane_id" '#{pane_index}')"
		pid="$(tq "$pane_id" '#{pane_pid}')"
		cmd="$(tq "$pane_id" '#{pane_current_command}')"
		cwd="$(tq "$pane_id" '#{pane_current_path}')"

		local is_busy=0
		case "$safe" in
			*" $cmd "*) ;;
			*) is_busy=1 ;;
		esac
		if [ "$is_busy" -eq 0 ] && [ -n "$pid" ]; then
			# Backgrounded jobs don't show up as pane_current_command.
			[ -n "$(pgrep -P "$pid" 2>/dev/null)" ] && is_busy=1
		fi

		case "$refuse" in
			*" $cmd "*)
				REFUSE_COUNT=$((REFUSE_COUNT + 1))
				REFUSE_REPORT="${REFUSE_REPORT}  pane ${idx}: ${cmd}"$'\n'
				;;
		esac

		if [ "$is_busy" -eq 1 ]; then
			BUSY_COUNT=$((BUSY_COUNT + 1))
			BUSY_REPORT="${BUSY_REPORT}  pane ${idx}: ${cmd}   ${cwd}"$'\n'
		fi
	done
}

# --- manifest construction -------------------------------------------------

write_meta() {
	local stage="$1" kind="$2"
	printf 'meta\t1\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$(date '+%s')" \
		"$(hostname)" \
		"$(tmux -V | cut -d' ' -f2)" \
		"$kind" \
		"$(tmux show-option -gv base-index 2>/dev/null || echo 0)" \
		"$(tmux show-option -gv pane-base-index 2>/dev/null || echo 0)" \
		>>"$stage/manifest"
}

write_session_record() {
	local stage="$1" sid="$2"
	local name active alternate
	name="$(tq "$sid" '#{session_name}')"
	active="$(tmux list-windows -t "$sid" -F '#{window_active}#{window_name}' 2>/dev/null |
		sed -n 's/^1//p' | head -1)"
	alternate=""
	printf 'session\t%s\t%s\t%s\n' \
		"$(b64enc "$name")" "$(b64enc "$active")" "$(b64enc "$alternate")" \
		>>"$stage/manifest"
}

# Appends one window record plus its pane records, and captures pane contents.
# Returns non-zero on any failure so the caller can abort before killing.
capture_window() {
	local stage="$1" wid="$2"
	local widx wname layout auto zoomed w h wactive
	local capture area

	widx="$(tq "$wid" '#{window_index}')"     || return 1
	wname="$(tq "$wid" '#{window_name}')"
	layout="$(tq "$wid" '#{window_layout}')"  || return 1
	zoomed="$(tq "$wid" '#{window_zoomed_flag}')"
	w="$(tq "$wid" '#{window_width}')"
	h="$(tq "$wid" '#{window_height}')"
	wactive="$(tq "$wid" '#{window_active}')"
	[ -n "$widx" ] && [ -n "$layout" ] || return 1

	auto="$(tmux show-window-options -vt "$wid" automatic-rename 2>/dev/null)"
	[ -z "$auto" ] && auto=":"

	printf 'window\t%s\t%s\t%s\t%s\t%s\t%sx%s\t%s\n' \
		"$widx" "$(b64enc "$wname")" "$(b64enc "$layout")" \
		"$auto" "${zoomed:-0}" "${w:-0}" "${h:-0}" "${wactive:-0}" \
		>>"$stage/manifest" || return 1

	capture="$(get_tmux_option "$capture_contents_option" "$default_capture_contents")"
	area="$(get_tmux_option "$capture_area_option" "$default_capture_area")"

	local pane_id pidx pactive cwd title cur_cmd full_cmd ppid
	local n=0
	for pane_id in $(tmux list-panes -t "$wid" -F '#{pane_id}' 2>/dev/null); do
		pidx="$(tq "$pane_id" '#{pane_index}')"
		pactive="$(tq "$pane_id" '#{pane_active}')"
		ppid="$(tq "$pane_id" '#{pane_pid}')"
		cwd="$(tq "$pane_id" '#{pane_current_path}')"
		title="$(tq "$pane_id" '#{pane_title}')"
		cur_cmd="$(tq "$pane_id" '#{pane_current_command}')"
		[ -n "$pidx" ] || return 1

		full_cmd=""
		[ -n "$ppid" ] && full_cmd="$(pane_full_command "$ppid")"

		printf 'pane\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$widx" "$pidx" \
			"$(b64enc "$cwd")" "$(b64enc "$title")" \
			"$(b64enc "$cur_cmd")" "$(b64enc "$full_cmd")" \
			"${pactive:-0}" \
			>>"$stage/manifest" || return 1

		if [ "$capture" = "on" ] && [ "$area" != "off" ]; then
			mkdir -p "$stage/panes" || return 1
			local start=0
			if [ "$area" = "full" ]; then
				start="-$(tq "$pane_id" '#{history_size}')"
				[ "$start" = "-" ] && start=0
			fi
			tmux capture-pane -pJ -e -S "$start" -t "$pane_id" \
				>"$stage/panes/${widx}.${pidx}" || return 1
		fi
		n=$((n + 1))
	done

	[ "$n" -gt 0 ] || return 1
	printf '%s' "$n"
	return 0
}

# Re-parse what was actually committed rather than trusting the write. A
# half-written manifest that still parses is worse than no manifest at all.
verify_manifest() {
	local dir="$1" expect_windows="$2" expect_panes="$3"
	local got_w got_p
	[ -s "$dir/manifest" ] || return 1
	grep -q '^meta	' "$dir/manifest" || return 1
	got_w="$(grep -c '^window	' "$dir/manifest" || true)"
	got_p="$(grep -c '^pane	' "$dir/manifest" || true)"
	[ "$got_w" -eq "$expect_windows" ] || return 1
	[ "$got_p" -eq "$expect_panes" ] || return 1
	# Every base64 field must decode.
	local kind f2 f3 f4 f5 f6 f7 _rest
	while IFS="$TAB" read -r kind f2 f3 f4 f5 f6 f7 _rest; do
		case "$kind" in
			session)
				b64dec "$f2" >/dev/null 2>&1 || return 1
				b64dec "$f3" >/dev/null 2>&1 || return 1
				b64dec "$f4" >/dev/null 2>&1 || return 1
				;;
			window)
				b64dec "$f3" >/dev/null 2>&1 || return 1
				b64dec "$f4" >/dev/null 2>&1 || return 1
				;;
			pane)
				b64dec "$f4" >/dev/null 2>&1 || return 1
				b64dec "$f5" >/dev/null 2>&1 || return 1
				b64dec "$f6" >/dev/null 2>&1 || return 1
				b64dec "$f7" >/dev/null 2>&1 || return 1
				;;
		esac
	done <"$dir/manifest"
	return 0
}

# Snapshot resurrect's current `last` into the entry for forensics/undo.
snapshot_resurrect_last() {
	local stage="$1"
	resurrect_installed || return 0
	local l target
	l="$(resurrect_dir)/last"
	[ -e "$l" ] || return 0
	target="$(resolve_link "$l")"
	[ -f "$target" ] && cp "$target" "$stage/resurrect-last.pre" 2>/dev/null
	return 0
}
