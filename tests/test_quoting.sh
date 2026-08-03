#!/usr/bin/env bash
# BLOCKER 2: device-side shell re-parsing under a root adbd. The injection
# point is the FIRST device call for a file -- gp_remote_stat's `ls -l`/`stat`
# -- which runs long before any gate can refuse anything. Local quoting does
# not survive the trip: adb shell re-parses its argument on the device, so an
# unquoted path containing `;`, `*`, or a space is interpreted as syntax by a
# root shell. gp_shq is the fix; this file proves it holds.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

# --- gp_shq unit tests ---
# Round-trip through a REAL shell parse rather than pinning to one escaping
# style: `eval` on the quoted output must reproduce the original byte-for-byte
# no matter what metacharacters it contains. This is exactly what the device
# shell does to the string gp_shq produces.
for case in "plain" "a b" "a;rm -rf /" "it's" "*.jpg" 'a"b' $'tab\ttab' ""; do
    q="$(gp_shq "$case")"
    recovered="$(eval "printf '%s' $q")"
    assert_eq "$case" "$recovered" "gp_shq round-trips [$case] through a real shell parse"
done

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
trap 'rm -rf "$s"' EXIT
gp_hash_setup   # default scenario: device md5, paired with local md5sum

# --- direct call-site proof: gp_remote_stat / gp_remote_hash / rm ---
# A filename containing both a space and a semicolon, where the text after
# the semicolon is itself a valid shell command. If any call site interpolates
# the path unquoted, the device shell (root) executes `touch` on the marker
# the moment that call site is reached -- exactly the "IMG_x;rm -rf /sdcard.jpg"
# scenario from the review, made detectable instead of destructive.
#
# The marker path is referenced via an exported env var ($MARKER_PATH), not
# embedded literally, because a real filename cannot itself contain '/' --
# the injected command still resolves it (the stub inherits the environment
# like any real subprocess) but the on-disk fixture name stays slash-free.
marker="$s/INJECTED_A"
export MARKER_PATH="$marker"
evil='IMG 20260731_130000;touch $MARKER_PATH;echo pwned'
content="danger zone payload"
gp_scenario_add_photo "$s" "$evil" "$content"
remote="/sdcard/DCIM/Camera/$evil"

rstat="$(gp_remote_stat "$remote" 2>/dev/null)"
assert_eq "${#content}" "$(cut -f1 <<< "$rstat")" \
    "gp_remote_stat resolves the size of a space+semicolon-named file, not a mis-split path"
assert_missing "$marker" "gp_remote_stat (the FIRST device call for a file) does not execute the embedded command"

want_hash="$(printf '%s' "$content" | md5sum | awk '{print $1}')"
got_hash="$(gp_remote_hash "$remote" 2>/dev/null)"
assert_eq "$want_hash" "$got_hash" "gp_remote_hash resolves the correct hash for the maliciously-named file"
assert_missing "$marker" "gp_remote_hash does not execute the embedded command"

: > "$s/log"
adb shell rm "$(gp_shq "$remote")" >/dev/null 2>&1
assert_missing "$marker" "the device-side rm call site does not execute the embedded command"
assert_missing "$s/fs/sdcard/DCIM/Camera/$evil" "rm still removed the actual (correctly quoted) file"

# --- gp_probe_camera_dir: same helper, fixed candidates, still proven quoted ---
assert_eq "/sdcard/DCIM/Camera" "$(gp_probe_camera_dir 2>/dev/null)" \
    "gp_probe_camera_dir still resolves correctly with gp_shq applied"

# --- end-to-end proof through gp_run: the whole pipeline, not just the units ---
marker2="$s/INJECTED_B"
export MARKER_PATH2="$marker2"
evil2='IMG 20260801_090000;touch $MARKER_PATH2;X.jpg'
gp_scenario_add_photo "$s" "$evil2" "second payload"
GLASS_PULL_STATE="$s/state"
GP_DEST_ROOT="$s/dest"
GP_DELETE=1
GP_DRY_RUN=0
gp_run >/dev/null 2>&1 || true
assert_missing "$marker2" "a full gp_run pass over a malicious filename executes nothing on the device"
assert_missing "$s/fs/sdcard/DCIM/Camera/$evil2" "the malicious-but-legitimate file was still pulled and deleted normally"

gp_test_summary
