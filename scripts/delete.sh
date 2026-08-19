#!/usr/bin/env bash
# Permanently remove a parked entry. Usage: delete.sh <entry-id>
set -uo pipefail

PARK_CMD="delete"
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$CURRENT_DIR/helpers.sh"

ENTRY_ID="${1:-}"
is_entry_id "$ENTRY_ID" || die "bad entry id"

D="$(entries_dir)/$ENTRY_ID"
[ -d "$D" ] || die "no parked entry $ENTRY_ID"

TAB="$(printf '\t')"
SESS="$(b64dec "$(awk -F"$TAB" '$1=="session"{print $2; exit}' "$D/manifest" 2>/dev/null)")"

# Take the entry out of the store by rename first, so a concurrent unpark of the
# same id loses the race rather than half-restoring a directory being deleted.
GONE="$(park_dir)/.deleting-$ENTRY_ID-$$"
mv "$D" "$GONE" 2>/dev/null || die "entry $ENTRY_ID is busy"
rm -rf "$GONE"

log_line "deleted entry $ENTRY_ID (session '$SESS')"
msg "deleted parked entry for '$SESS'"
