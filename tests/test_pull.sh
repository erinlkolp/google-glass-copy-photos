#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
GLASS_PULL_STATE="$s/state"; export GLASS_PULL_STATE
trap 'rm -rf "$s"' EXIT

GP_DEST_ROOT="$s/dest"
GP_DELETE=1
GP_DRY_RUN=0
cam=/sdcard/DCIM/Camera
today="$(date +%Y-%m-%d)"

gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "good one"
gp_scenario_add_photo "$s" "IMG_20260731_013605.jpg" "another"
gp_scenario_add_photo "$s" "IMG_20260731_013715.jpg" "will fail to pull"
gp_scenario_add_photo "$s" "IMG_20260731_013720.jpg" "will corrupt"
gp_scenario_add_photo "$s" "IMG_nodate.jpg"          "no date in name"
gp_scenario_add_photo "$s" "notes.txt"               "not media"

printf 'IMG_20260731_013715.jpg\n' > "$s/fail_pull"
printf 'IMG_20260731_013720.jpg\n' > "$s/corrupt_pull"

gp_run >/dev/null 2>"$s/run1.err" || true

# --- each refusal must come from the gate it is meant to test ---
# Without these, a fixture whose corruption also changes the file's length is
# refused by the SIZE gate, the hash gate never runs, and mutating the hash gate
# away leaves the suite green. Asserting WHICH gate fired is what keeps each
# gate independently proven.
assert_eq "1" "$(grep -c 'pull failed.*IMG_20260731_013715' "$s/run1.err")" "failed pull is refused by gate 1"
assert_eq "1" "$(grep -c 'hash mismatch.*IMG_20260731_013720' "$s/run1.err")" "equal-length corruption is refused by gate 3"
assert_eq "0" "$(grep -c 'size mismatch' "$s/run1.err")" "no file in this run was refused by the size gate"

# --- clean files: filed by date and deleted ---
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013601.jpg" "clean file is filed by date"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013605.jpg" "second clean file is filed"
gp_stub_deleted "$s" "IMG_20260731_013601.jpg"; assert_ok $? "verified file is deleted from device"

# --- mtime fallback: no date in the name, so the ls -l mtime files it ---
assert_exists "$GP_DEST_ROOT/${today%%-*}/$today/IMG_nodate.jpg" "undated name falls back to mtime"
assert_missing "$GP_DEST_ROOT/unfiled/IMG_nodate.jpg" "mtime fallback beats unfiled"

# --- failed pull: nothing local, nothing deleted ---
assert_missing "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013715.jpg" "failed pull leaves no local file"
gp_stub_deleted "$s" "IMG_20260731_013715.jpg"; assert_nonzero $? "failed pull does NOT delete from device"
assert_exists "$s/fs$cam/IMG_20260731_013715.jpg" "failed-pull file survives on device"

# --- hash mismatch: nothing filed, nothing deleted ---
gp_stub_deleted "$s" "IMG_20260731_013720.jpg"; assert_nonzero $? "hash mismatch does NOT delete from device"
assert_exists "$s/fs$cam/IMG_20260731_013720.jpg" "corrupted-pull file survives on device"
assert_eq "0" "$(find "$GP_DEST_ROOT" -name 'IMG_20260731_013720.jpg' | wc -l)" "corrupt file is never filed"

# --- non-media ignored entirely ---
gp_stub_deleted "$s" "notes.txt"; assert_nonzero $? "non-media is not deleted"
assert_missing "$GP_DEST_ROOT/unfiled/notes.txt" "non-media is not pulled"

# --- the successful deletion actually removed the device file ---
# gp_stub_deleted only proves `rm` was LOGGED. Assert the file is really gone,
# or the positive case is weaker than every negative case beside it.
assert_missing "$s/fs$cam/IMG_20260731_013601.jpg" "deleted file is really gone from the device"

# --- only the verified files were filed; nothing partial landed ---
# (The old '*.part' assertion here was vacuous: nothing in the implementation
# ever creates a .part file, so it could not fail against any behaviour.)
assert_eq "3" "$(find "$GP_DEST_ROOT" -type f | wc -l)" "exactly the three verified files were filed"

# --- index reflects only successes ---
gp_index_has "IMG_20260731_013601.jpg"; assert_ok      $? "success is indexed"
gp_index_has "IMG_20260731_013715.jpg"; assert_nonzero $? "failed pull is not indexed"
gp_index_has "IMG_20260731_013720.jpg"; assert_nonzero $? "hash mismatch is not indexed"

# --- rerun: retries the failures, does not re-pull successes ---
rm -f "$s/fail_pull" "$s/corrupt_pull"
: > "$s/log"
gp_run >/dev/null 2>&1 || true
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013715.jpg" "rerun recovers the previously failed pull"
assert_eq "0" "$(grep -c 'pull .*IMG_20260731_013601.jpg' "$s/log")" "rerun does not re-pull an indexed file"

# --- failed move into destination: must not delete ---
# This is the ONLY test proving gate 4 blocks a deletion. It cannot work as
# root, which ignores directory permissions — so rather than skipping silently
# (which would let the suite print "0 failed" with gate 4 unproven), fail loudly.
if [[ "$(id -u)" -eq 0 ]]; then
    assert_ok 1 "gate 4 is unprovable as root — re-run the suite as a normal user"
fi
if [[ "$(id -u)" -ne 0 ]]; then
    gp_scenario_new >/dev/null
    s2="$GP_STUB_DIR"
    GLASS_PULL_STATE="$s2/state"
    GP_DEST_ROOT="$s2/dest"
    gp_scenario_add_photo "$s2" "IMG_20260801_101010.jpg" "unmovable"
    mkdir -p "$GP_DEST_ROOT/2026/2026-08-01"
    chmod 500 "$GP_DEST_ROOT/2026/2026-08-01"
    gp_run >/dev/null 2>&1 || true
    gp_stub_deleted "$s2" "IMG_20260801_101010.jpg"; assert_nonzero $? "failed move does NOT delete from device"
    assert_exists "$s2/fs$cam/IMG_20260801_101010.jpg" "unmovable file survives on device"
    gp_index_has "IMG_20260801_101010.jpg"; assert_nonzero $? "failed move is not indexed"
    chmod 700 "$GP_DEST_ROOT/2026/2026-08-01"
    rm -rf "$s2"
fi

# --- truncated pull: the SIZE gate must catch it ---
# This is the fixture that gives the size-mismatch branch coverage. Without it
# nothing reaches that branch, and mutating it away leaves the suite green --
# even though its comment calls it the defence against a link drop truncating
# both the pull and the exec-out read at the same boundary.
gp_scenario_new >/dev/null
s5="$GP_STUB_DIR"
GLASS_PULL_STATE="$s5/state"
GP_DEST_ROOT="$s5/dest"
GP_DELETE=1
gp_scenario_add_photo "$s5" "IMG_20260803_090000.jpg" "twelve bytes here"
printf 'IMG_20260803_090000.jpg\n' > "$s5/truncate_pull"
gp_run >/dev/null 2>"$s5/err" || true
assert_eq "1" "$(grep -c 'size mismatch.*IMG_20260803_090000' "$s5/err")" "truncated pull is refused by gate 2"
gp_stub_deleted "$s5" "IMG_20260803_090000.jpg"; assert_nonzero $? "truncated pull is NOT deleted"
assert_exists "$s5/fs$cam/IMG_20260803_090000.jpg" "truncated-pull file survives on device"
assert_eq "0" "$(find "$GP_DEST_ROOT" -type f 2>/dev/null | wc -l)" "truncated file is never filed"
rm -rf "$s5"

# --- no remote size available: pulls and files, but refuses to delete ---
# The hash alone cannot tell a complete read from a truncation that hit both the
# pull and the exec-out channel at the same boundary. The size comparison is
# what closes that, so losing it must cost deletion, not silently pass.
gp_scenario_new >/dev/null
s4="$GP_STUB_DIR"
GLASS_PULL_STATE="$s4/state"
GP_DEST_ROOT="$s4/dest"
GP_DELETE=1
touch "$s4/no_size"
gp_scenario_add_photo "$s4" "IMG_20260802_121212.jpg" "sizeless"
gp_run >/dev/null 2>&1 || true
assert_exists "$GP_DEST_ROOT/2026/2026-08-02/IMG_20260802_121212.jpg" "file with no remote size is still pulled and filed"
gp_stub_deleted "$s4" "IMG_20260802_121212.jpg"; assert_nonzero $? "file with no remote size is NOT deleted"
assert_exists "$s4/fs$cam/IMG_20260802_121212.jpg" "unsized file survives on device"

# GP_SIZE_UNVERIFIED must be reset per file. It is a global mutated inside
# gp_process_file, so without the reset it would stay 1 for the rest of the
# process and silently suppress every later deletion. Restore the size source
# and confirm the NEXT file is deleted normally.
rm -f "$s4/no_size"
gp_scenario_add_photo "$s4" "IMG_20260802_131313.jpg" "sized again"
gp_run >/dev/null 2>&1 || true
gp_stub_deleted "$s4" "IMG_20260802_131313.jpg"; assert_ok $? "GP_SIZE_UNVERIFIED is reset per file, so the next file deletes"
assert_missing "$s4/fs$cam/IMG_20260802_131313.jpg" "the next file is really gone from the device"
rm -rf "$s4"

# --- no hash available anywhere: pulls but refuses to delete ---
gp_scenario_new >/dev/null
s3="$GP_STUB_DIR"
GLASS_PULL_STATE="$s3/state"
GP_DEST_ROOT="$s3/dest"
printf 'none\n' > "$s3/hashtool"
touch "$s3/no_execout"
gp_scenario_add_photo "$s3" "IMG_20260801_101010.jpg" "unverifiable"
gp_run >/dev/null 2>&1 || true
gp_stub_deleted "$s3" "IMG_20260801_101010.jpg"; assert_nonzero $? "unverifiable file is never deleted"
assert_exists "$s3/fs$cam/IMG_20260801_101010.jpg" "unverifiable file survives on device"
rm -rf "$s3"

# --- FIX 5: device vanishing right after delete must not look like success ---
# gp_remote_stat returning nonzero is ambiguous on its own: "confirmed gone"
# (good) and "could not reach the device to check" (bad -- the copy is very
# likely still there) look identical. Before this fix, only the first case
# warned; the second was silently treated as a clean delete, and the file was
# indexed as fully processed while the device copy survived, skipped forever
# by every future run. The disconnect_after_rm fixture makes the stub's
# devices list go empty the instant after `rm`, exactly like a dropped cable.
gp_scenario_new >/dev/null
s6="$GP_STUB_DIR"
GLASS_PULL_STATE="$s6/state"
GP_DEST_ROOT="$s6/dest"
GP_DELETE=1
gp_scenario_add_photo "$s6" "IMG_20260804_100000.jpg" "vanishing act"
printf 'IMG_20260804_100000.jpg\n' > "$s6/disconnect_after_rm"
gp_run >/dev/null 2>"$s6/err" || true

assert_eq "1" "$(grep -c 'device vanished before deletion could be confirmed.*IMG_20260804_100000' "$s6/err")" \
    "an unreachable-after-delete device gets its own distinct warning"
assert_eq "0" "$(grep -c 'could not delete from device.*IMG_20260804_100000' "$s6/err")" \
    "the unreachable case is NOT reported as the still-there case"
assert_exists "$GP_DEST_ROOT/2026/2026-08-04/IMG_20260804_100000.jpg" \
    "the file is safely filed regardless of whether the delete could be confirmed"
gp_index_has "IMG_20260804_100000.jpg"; assert_ok $? \
    "the file is still indexed -- verification succeeded even though confirmation could not"
rm -rf "$s6"

# --- FIX 8: an unwritable index must not strand the file on the device ---
# The photo is already safely on disk and verified by the time gp_index_add
# runs (gate 4 already moved it into place). A read-only state dir failing
# that write must degrade to a warning and let deletion proceed -- the
# alternative (blocking the delete, or dying under set -e) would be worse:
# either a duplicate re-pull forever, or a script that kills itself over
# nothing more than a missing audit-trail row.
if [[ "$(id -u)" -ne 0 ]]; then
    gp_scenario_new >/dev/null
    s7="$GP_STUB_DIR"
    ro_state7="$(mktemp -d)"
    chmod 500 "$ro_state7"
    GLASS_PULL_STATE="$ro_state7/nested/state"
    GP_DEST_ROOT="$s7/dest"
    GP_DELETE=1
    gp_scenario_add_photo "$s7" "IMG_20260805_090000.jpg" "index write will fail"
    gp_run >/dev/null 2>"$s7/err" || true

    assert_eq "1" "$(grep -c 'could not record IMG_20260805_090000.jpg in the index' "$s7/err")" \
        "an unwritable index produces the FIX 8 warning"
    assert_exists "$GP_DEST_ROOT/2026/2026-08-05/IMG_20260805_090000.jpg" \
        "the file is still filed even though the index write failed"
    gp_stub_deleted "$s7" "IMG_20260805_090000.jpg"; assert_ok $? \
        "deletion still proceeds despite the index write failure -- it is not blocked"
    chmod 700 "$ro_state7"
    rm -rf "$ro_state7" "$s7"
else
    assert_ok 1 "FIX 8 integration test is unprovable as root — re-run the suite as a normal user"
fi

gp_test_summary
