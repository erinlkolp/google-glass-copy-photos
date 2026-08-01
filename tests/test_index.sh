#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

GLASS_PULL_STATE="$(mktemp -d)"
GLASS_PULL_STATE_ORIGINAL="$GLASS_PULL_STATE"
export GLASS_PULL_STATE
tmp_nested="$(mktemp -d)"
trap 'rm -rf "$GLASS_PULL_STATE_ORIGINAL" "$tmp_nested"' EXIT

assert_eq "$GLASS_PULL_STATE/pulled.tsv" "$(gp_index_path)" "index path honours GLASS_PULL_STATE"

gp_index_has "a.jpg"; assert_nonzero $? "empty index reports nothing present"

gp_index_add "a.jpg" 1234 "deadbeef" "/dest/2026/2026-07-31/a.jpg"
assert_exists "$(gp_index_path)" "index file created on first add"
gp_index_has "a.jpg"; assert_ok      $? "added file is present"
gp_index_has "b.jpg"; assert_nonzero $? "unrelated file is absent"

# Substring must not count as a match: the lookup is whole-field.
gp_index_has "a.jp"; assert_nonzero $? "prefix does not match"
gp_index_has "jpg";  assert_nonzero $? "suffix does not match"

gp_index_add "b.jpg" 99 "cafe" "/dest/unfiled/b.jpg"
assert_eq "2" "$(wc -l < "$(gp_index_path)")" "one row per add"
assert_eq "a.jpg"    "$(head -1 "$(gp_index_path)" | cut -f1)" "column 1 is the name"
assert_eq "1234"     "$(head -1 "$(gp_index_path)" | cut -f2)" "column 2 is the size"
assert_eq "deadbeef" "$(head -1 "$(gp_index_path)" | cut -f3)" "column 3 is the hash"
assert_eq "/dest/2026/2026-07-31/a.jpg" "$(head -1 "$(gp_index_path)" | cut -f4)" "column 4 is the path"

# Test case: state directory doesn't exist yet (coverage for mkdir -p)
# This exercises the critical "first-ever run has no state dir" path.
GLASS_PULL_STATE="$tmp_nested/nested/state"
export GLASS_PULL_STATE

# Verify the nested path doesn't exist yet
assert_missing "$(dirname "$(gp_index_path)")" "state dir does not exist before first add"

# gp_index_add must create the state directory
gp_index_add "c.jpg" 5678 "beef" "/dest/c.jpg"
assert_exists "$(gp_index_path)" "index file created in non-existent state dir"
assert_eq "c.jpg" "$(cut -f1 "$(gp_index_path)")" "row written to index in new state dir"

# --- FIX 6: gp_index_has must not false-negative via SIGPIPE ---
# `cut -f1 "$idx" | grep -Fxq -- "$name"` looks right but isn't: grep -q
# exits the instant it finds a match, so on an index large enough that cut
# is still writing when grep closes its end of the pipe, cut takes SIGPIPE
# (rc 141) and `pipefail` reports that 141 for the whole pipeline -- a false
# "not indexed" for a name that IS present, whenever it happens to be found
# before cut has finished producing the rest of the file. Needs enough data
# to exceed the ~64KB pipe buffer; a small index never triggers it.
# Fresh state dir, own cleanup (added to, not replacing, the trap above --
# traps are shell-global, and a bare `trap ... EXIT` here would silently drop
# the earlier cleanup of $GLASS_PULL_STATE_ORIGINAL and $tmp_nested).
big_state="$(mktemp -d)"
trap 'rm -rf "$GLASS_PULL_STATE_ORIGINAL" "$tmp_nested" "$big_state"' EXIT
GLASS_PULL_STATE="$big_state"; export GLASS_PULL_STATE

gp_index_add "TARGET.jpg" 1 "hash0" "/dest/TARGET.jpg"
for i in $(seq 1 6000); do
    gp_index_add "filler-$i-abcdefghijklmnopqrstuvwxyz.jpg" "$i" "deadbeef$i" "/dest/unfiled/filler-$i.jpg"
done
idx_size="$(stat -c %s "$(gp_index_path)")"
if [[ "$idx_size" -le 65536 ]]; then
    assert_ok 1 "fixture index exceeds the 64KB pipe buffer (got $idx_size bytes) -- widen it if this fails"
fi

# pipefail is what actually turns cut's SIGPIPE into a false "not indexed":
# every real invocation runs under gp_main's `set -euo pipefail`, but no
# sourced test does by default, so this must be turned on explicitly here or
# the bug this section exists to catch cannot reproduce at all.
set -o pipefail

gp_index_has "TARGET.jpg"; assert_ok $? "a name near the start of a >64KB index is still found"
gp_index_has "filler-6000-abcdefghijklmnopqrstuvwxyz.jpg"; assert_ok $? "a name at the end of a >64KB index is found"
gp_index_has "not-there-at-all.jpg"; assert_nonzero $? "a genuinely absent name is still correctly reported absent"

# --- FIX 8: a read-only state dir must warn cleanly, not leak a raw error ---
# Before this fix, `printf ... >> "$idx"` against a read-only directory raised
# an unguarded bash error ("glass-pull: line N: ...: Permission denied") that
# leaked straight to the user, and (since gp_index_add's own failure was never
# checked at its call site either) would have killed the whole run under
# set -e if it ever ran there directly. The photo is already safely on disk
# by the time gp_index_add runs, so this must degrade to a warning, never a
# hard failure, and never block the device-side delete that follows it.
if [[ "$(id -u)" -ne 0 ]]; then
    ro_state="$(mktemp -d)"
    chmod 500 "$ro_state"
    GLASS_PULL_STATE="$ro_state/nested"; export GLASS_PULL_STATE

    gp_index_add "readonly.jpg" 42 "deadbeef" "/dest/readonly.jpg" 2>/dev/null
    out_rc=$?
    assert_eq "0" "$out_rc" "gp_index_add returns 0 even when the state dir is unwritable"

    err_text="$(gp_index_add "readonly.jpg" 42 "deadbeef" "/dest/readonly.jpg" 2>&1 >/dev/null)"
    assert_eq "1" "$(printf '%s\n' "$err_text" | grep -c 'glass-pull: warning:.*could not record')" \
        "a proper gp_warn is emitted, not a raw bash error"
    assert_eq "0" "$(printf '%s\n' "$err_text" | grep -ci 'permission denied')" \
        "the raw bash 'Permission denied' text does not leak to the user"

    chmod 700 "$ro_state"
    rm -rf "$ro_state"
else
    assert_ok 1 "FIX 8 read-only-state-dir test is unprovable as root — re-run the suite as a normal user"
fi

gp_test_summary
