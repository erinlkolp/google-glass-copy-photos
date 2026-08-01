#!/usr/bin/env bash
# FIX 7: an empty camera directory enumeration is otherwise indistinguishable
# from a normal "nothing to do" success -- both print
# "0 pulled, 0 already had, 0 failed" and return 0. Also: gp_run's return
# value and counters are asserted on directly here. Every other call site in
# this suite is `gp_run ... || true`, so the return value has never actually
# been checked anywhere.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

# --- a genuinely empty camera directory gets its own message ---
gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
GLASS_PULL_STATE="$s/state"
GP_DEST_ROOT="$s/dest"
GP_DRY_RUN=0
gp_run >/dev/null 2>"$s/err"
rc=$?
assert_eq "0" "$rc" "gp_run on a genuinely empty camera dir returns 0"
assert_eq "1" "$(grep -c 'camera directory is empty; nothing to pull' "$s/err")" \
    "an empty enumeration gets a distinct, explicit message"
assert_eq "1" "$(grep -c '^glass-pull: 0 pulled, 0 already had, 0 failed$' "$s/err")" \
    "counters are still reported after the distinct message"
rm -rf "$s"

# --- non-empty directory, but nothing is media: NOT the same message ---
gp_scenario_new >/dev/null
s2="$GP_STUB_DIR"
GLASS_PULL_STATE="$s2/state"
GP_DEST_ROOT="$s2/dest"
gp_scenario_add_photo "$s2" "notes.txt" "not media"
gp_scenario_add_photo "$s2" "readme.md" "also not media"
gp_run >/dev/null 2>"$s2/err"
rc=$?
assert_eq "0" "$rc" "gp_run over all-non-media files still returns 0"
assert_eq "0" "$(grep -c 'camera directory is empty' "$s2/err")" \
    "a non-empty (but all-non-media) directory does NOT get the empty-dir message"
rm -rf "$s2"

# --- a normal successful run: exact counters, rc 0, checked directly ---
# GP_DELETE=0 here on purpose: with the default GP_DELETE=1 the files would
# be removed from the device by the first run, leaving the second run's
# enumeration genuinely empty (the case above) rather than exercising the
# "already had" skip path this section means to check.
gp_scenario_new >/dev/null
s3="$GP_STUB_DIR"
GLASS_PULL_STATE="$s3/state"
GP_DEST_ROOT="$s3/dest"
GP_DELETE=0
gp_scenario_add_photo "$s3" "IMG_20260731_150000.jpg" "one"
gp_scenario_add_photo "$s3" "IMG_20260731_150001.jpg" "two"
gp_scenario_add_photo "$s3" "IMG_20260731_150002.jpg" "three"
gp_run >/dev/null 2>"$s3/err"
rc=$?
assert_eq "0" "$rc" "a fully successful run returns 0, checked directly (not || true)"
assert_eq "1" "$(grep -c '^glass-pull: 3 pulled, 0 already had, 0 failed$' "$s3/err")" \
    "counters are exact: 3 pulled, 0 already had, 0 failed"

# rerun: all three now skipped, still rc 0
gp_run >/dev/null 2>"$s3/err2"
rc=$?
assert_eq "0" "$rc" "a rerun over already-indexed files returns 0, checked directly"
assert_eq "1" "$(grep -c '^glass-pull: 0 pulled, 3 already had, 0 failed$' "$s3/err2")" \
    "rerun counters are exact: 0 pulled, 3 already had, 0 failed"
rm -rf "$s3"

# --- a run with a real failure: gp_run's return value must actually be nonzero ---
gp_scenario_new >/dev/null
s4="$GP_STUB_DIR"
GLASS_PULL_STATE="$s4/state"
GP_DEST_ROOT="$s4/dest"
GP_DELETE=1
gp_scenario_add_photo "$s4" "IMG_20260731_160000.jpg" "will fail"
printf 'IMG_20260731_160000.jpg\n' > "$s4/fail_pull"
gp_run >/dev/null 2>"$s4/err"
rc=$?
assert_nonzero "$rc" "a run with a failed pull returns nonzero, checked directly (not || true)"
assert_eq "1" "$(grep -c '^glass-pull: 0 pulled, 0 already had, 1 failed$' "$s4/err")" \
    "counters are exact: 0 pulled, 0 already had, 1 failed"
rm -rf "$s4"

gp_test_summary
