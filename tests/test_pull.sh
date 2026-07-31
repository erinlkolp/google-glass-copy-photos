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

# --- staging never leaks into the destination ---
assert_eq "0" "$(find "$GP_DEST_ROOT" -name '*.part' | wc -l)" "no partial files in destination"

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
# Skipped as root, which ignores directory permissions.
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

gp_test_summary
