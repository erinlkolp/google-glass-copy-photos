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

# --- a FAILED enumeration must be reported as failed, never as "empty" ---
# Reproduces a device dropping off USB between preflight and the camera-dir
# `ls`. The stub's enum_fail marker makes exactly that one call fail the way
# real adb does locally (message on stderr, genuine nonzero exit) -- distinct
# from every other stub branch, which exits 0 to match the device's own
# non-propagation of remote exit codes. Two photos exist on the "device" to
# make the point concrete: a false "empty" claim here would be a false
# positive over real, unpulled files, not just an ambiguous no-op.
#
# gp_run captures this rc via a pipeline (`adb ... | tr -d '\r'`), and a
# pipeline's exit status only reflects a non-last command's failure under
# pipefail. Every real invocation runs under gp_main's `set -euo pipefail`,
# but no sourced test does by default (see the same note in test_index.sh),
# so it must be turned on explicitly here or this rc is silently masked by
# tr's own rc 0 and the bug this test exists to catch cannot reproduce.
set -o pipefail
gp_scenario_new >/dev/null
s0="$GP_STUB_DIR"
GLASS_PULL_STATE="$s0/state"
GP_DEST_ROOT="$s0/dest"
gp_scenario_add_photo "$s0" "IMG_20260731_170000.jpg" "one"
gp_scenario_add_photo "$s0" "IMG_20260731_170001.jpg" "two"
: > "$s0/enum_fail"
gp_run >/dev/null 2>"$s0/err"
rc=$?
assert_nonzero "$rc" "a failed enumeration makes gp_run return nonzero"
assert_eq "0" "$(grep -c 'camera directory is empty' "$s0/err")" \
    "a failed enumeration does NOT print the empty-directory message"
assert_eq "1" "$(grep -c 'could not list the camera directory' "$s0/err")" \
    "a failed enumeration prints a clear listing-failed error"
assert_eq "1" "$(grep -c 'UNKNOWN' "$s0/err")" \
    "the error states the device contents are unknown, not confirmed empty"
assert_eq "0" "$(grep -c 'pulled.*already had.*failed' "$s0/err")" \
    "no counters summary is printed -- it would imply a completed run"
rm -rf "$s0"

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

# --- regression: adb consuming stdin must not truncate the run ---
# `adb` reads and consumes its stdin on every invocation (real adb always
# does; tests/stub/adb now drains stdin near the top for exactly this
# reason). gp_run's loop used to be fed via `done <<< "$names"`, a
# here-string attached to the loop's stdin. The FIRST adb call inside the
# loop body (gp_process_file -> gp_remote_stat) would then read and discard
# every remaining filename off that here-string, so the loop silently
# stopped after one iteration while still printing a clean success summary.
# On real hardware this processed 1 of 9 photos and reported
# "1 pulled, 0 already had, 0 failed", exit 0. Five files here (more than
# one, so a truncation-after-first-iteration bug is unambiguous) prove the
# loop gets through all of them, not just the first.
gp_scenario_new >/dev/null
s8="$GP_STUB_DIR"
GLASS_PULL_STATE="$s8/state"
GP_DEST_ROOT="$s8/dest"
GP_DELETE=0
gp_scenario_add_photo "$s8" "IMG_20260731_180001.jpg" "one"
gp_scenario_add_photo "$s8" "IMG_20260731_180002.jpg" "two"
gp_scenario_add_photo "$s8" "IMG_20260731_180003.jpg" "three"
gp_scenario_add_photo "$s8" "IMG_20260731_180004.jpg" "four"
gp_scenario_add_photo "$s8" "IMG_20260731_180005.jpg" "five"
gp_run >/dev/null 2>"$s8/err"
rc=$?
assert_eq "0" "$rc" "a multi-file run with adb consuming stdin still returns 0"
assert_eq "1" "$(grep -c '^glass-pull: 5 pulled, 0 already had, 0 failed$' "$s8/err")" \
    "all five files are processed, not just the first (stdin-consumption regression)"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_180001.jpg" "file 1 of 5 reached its destination"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_180002.jpg" "file 2 of 5 reached its destination"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_180003.jpg" "file 3 of 5 reached its destination"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_180004.jpg" "file 4 of 5 reached its destination"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_180005.jpg" "file 5 of 5 reached its destination"
rm -rf "$s8"

gp_test_summary
