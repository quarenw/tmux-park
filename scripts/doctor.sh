#!/usr/bin/env bash
# Health check and repair. Usage: doctor.sh [--repair]
#
# Also repairs a dangling resurrect `last` symlink. That failure mode exists
# independently of this plugin: resurrect stamps its save filename to the second
# and save_all does a truncating write followed by `cmp -s` / `rm`, so two saves
# within one second delete the file `last` points at. With @continuum-restore on,
# a dangling `last` means boot-time auto-restore silently does nothing.
set -uo pipefail

PARK_CMD="doctor"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

TAB="$(printf '\t')"
REPAIR=0
[ "${1:-}" = "--repair" ] && REPAIR=1

problems=0
say() { printf '%s\n' "$1"; }

say "tmux-park doctor"
say "store: $(park_dir)"
say ""

# --- store ------------------------------------------------------------------

if [ ! -d "$(entries_dir)" ]; then
	say "store not initialised yet (nothing parked)"
else
	stale_days="$(get_tmux_option "$stale_days_option" "$default_stale_days")"
	now="$(date '+%s')"
	n=0
	for d in "$(entries_dir)"/*; do
		[ -d "$d" ] || continue
		n=$((n + 1))
		id="$(basename "$d")"
		if [ ! -f "$d/manifest" ]; then
			say "BROKEN  $id: no manifest"
			problems=$((problems + 1))
			[ "$REPAIR" -eq 1 ] && rm -rf "$d" && say "        removed"
			continue
		fi
		epoch="$(awk -F"$TAB" '$1=="meta"{print $3; exit}' "$d/manifest")"
		host="$(awk -F"$TAB"  '$1=="meta"{print $4; exit}' "$d/manifest")"
		sess="$(b64dec "$(awk -F"$TAB" '$1=="session"{print $2; exit}' "$d/manifest")")"
		age_days=$(( (now - ${epoch:-$now}) / 86400 ))
		[ "$age_days" -gt "$stale_days" ] &&
			say "STALE   $id: '$sess', ${age_days}d old"
		[ "$host" != "$(hostname)" ] &&
			say "FOREIGN $id: '$sess', parked on $host"
		missing=0
		while IFS="$TAB" read -r _k _w _p b64cwd _rest; do
			[ "$_k" = "pane" ] || continue
			cwd="$(b64dec "$b64cwd")"
			[ -d "$cwd" ] || missing=$((missing + 1))
		done <<EOF
$(grep "^pane${TAB}" "$d/manifest")
EOF
		[ "$missing" -gt 0 ] &&
			say "CWDGONE $id: '$sess', $missing pane(s) have a missing directory"
	done
	say "$n parked entr$([ "$n" -eq 1 ] && printf 'y' || printf 'ies')"

	# Reclaim interrupted operations.
	for d in "$(park_dir)"/.unparking-* "$(park_dir)"/.deleting-*; do
		[ -d "$d" ] || continue
		say "ORPHAN  $(basename "$d") (interrupted operation)"
		problems=$((problems + 1))
		if [ "$REPAIR" -eq 1 ]; then
			base="$(basename "$d")"
			id="${base#.unparking-}"; id="${id#.deleting-}"; id="${id%-*}"
			if is_entry_id "$id" && [ ! -d "$(entries_dir)/$id" ]; then
				mv "$d" "$(entries_dir)/$id" && say "        recovered as $id"
			else
				rm -rf "$d" && say "        removed"
			fi
		fi
	done
fi

say ""

# --- resurrect --------------------------------------------------------------

if ! resurrect_installed; then
	say "tmux-resurrect: not installed (park works standalone)"
else
	rdir="$(resurrect_dir)"
	say "tmux-resurrect: $rdir"
	last="$rdir/last"
	if [ -L "$last" ] && [ ! -e "$last" ]; then
		say "BROKEN  'last' is a dangling symlink -> $(readlink "$last")"
		problems=$((problems + 1))
		if [ "$REPAIR" -eq 1 ]; then
			newest="$(ls -t "$rdir"/tmux_resurrect_*.txt 2>/dev/null | head -1)"
			if [ -n "$newest" ]; then
				ln -s "$(basename "$newest")" "$rdir/.last.doctor.$$" &&
					mv -f "$rdir/.last.doctor.$$" "$last" &&
					say "        repaired -> $(basename "$newest")"
			else
				say "        no save files to point at"
			fi
		else
			say "        run 'doctor.sh --repair' to fix"
		fi
	elif [ -e "$last" ]; then
		say "        last -> $(basename "$(resolve_link "$last")") ($(grep -c '^pane	' "$last" 2>/dev/null || echo 0) panes)"
	else
		say "        no save file yet"
	fi

	hook="$(get_tmux_option "@resurrect-hook-post-save-layout" "")"
	case "$hook" in
		*"$hook_marker"*) say "        save filter: installed" ;;
		"")               say "        save filter: NOT installed (@park-install-resurrect-hook)" ;;
		*)                say "        save filter: NOT installed; hook held by: $hook" ;;
	esac
	saved="$(get_tmux_option "$saved_hook_option" "")"
	[ -n "$saved" ] && say "        chained user hook: $saved"
fi

say ""
if [ "$problems" -eq 0 ]; then
	say "no problems found"
	exit 0
fi
say "$problems problem(s) found"
if [ "$REPAIR" -eq 0 ]; then
	say "re-run with --repair"
	exit 1
fi
exit 0
