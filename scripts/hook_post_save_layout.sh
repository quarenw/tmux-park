#!/usr/bin/env bash
# Chaining wrapper for @resurrect-hook-post-save-layout.
#
# Resurrect hooks hold a single command and are run with
#   printf -v args "%q " "$@"; eval "$hook $args"
# (helpers.sh:143). Two consequences shape this file:
#   - naively setting the option would clobber a hook the user or another
#     plugin had already installed, so the previous value is preserved in
#     @park-saved-hook-post-save-layout and re-run here;
#   - joining two commands with ';' would pass the save-file argument only to
#     the last one, so the arguments are forwarded explicitly with %q intact.
set -uo pipefail

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

prev="$(get_tmux_option "$saved_hook_option" "")"

# Self-recursion guard, in case a double install ever stored our own wrapper.
case "$prev" in
	*"$hook_marker"*) prev="" ;;
esac

if [ -n "$prev" ]; then
	args=""
	[ "$#" -gt 0 ] && printf -v args "%q " "$@"
	# A failing user hook must not take resurrect or park down with it.
	eval "$prev $args" || true
fi

exec "$CURRENT_DIR/filter_save.sh" "$@"
