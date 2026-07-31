#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
trap 'rm -rf "$s"' EXIT

# Camera must resolve to Camera, not the empty 100ANDRO that also exists.
assert_eq "/sdcard/DCIM/Camera" "$(gp_probe_camera_dir 2>/dev/null)" "finds the camera dir"

# Default scenario mirrors the real device: md5 only.
assert_eq "md5" "$(gp_probe_hash_tool 2>/dev/null)" "finds md5, as on the real device"

printf 'sha1sum\n' > "$s/hashtool"
assert_eq "sha1sum" "$(gp_probe_hash_tool 2>/dev/null)" "prefers sha1sum when present"

# A wrapped tool. The candidate list tries "busybox sha1sum" BEFORE
# "busybox md5sum", so an existence-based probe (`command -v busybox`) would
# wrongly select sha1sum here — busybox exists, but this one has no sha1sum
# applet. Execution-probing is what makes the probe agree with the later
# invocation. This assertion is the regression test for that.
printf 'busybox md5sum\n' > "$s/hashtool"
assert_eq "busybox md5sum" "$(gp_probe_hash_tool 2>/dev/null)" "selects the busybox applet that actually works"

printf 'none\n' > "$s/hashtool"
assert_eq "" "$(gp_probe_hash_tool 2>/dev/null)" "reports nothing when device has no hash tool"
gp_probe_hash_tool >/dev/null 2>&1; assert_nonzero $? "rc 1 when no hash tool"
printf 'md5\n' > "$s/hashtool"

assert_eq "sha1sum" "$(gp_local_hash_cmd sha1sum)"          "sha1sum maps to sha1sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd md5sum)"           "md5sum maps to md5sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd md5)"              "toolbox md5 maps to md5sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd 'busybox md5sum')" "busybox md5sum maps to md5sum"
assert_eq "sha1sum" "$(gp_local_hash_cmd '')"               "empty defaults to sha1sum"

# --- stat mode: the real device has no stat, so ls -l must carry it ---
gp_probe_stat_mode
assert_eq "ls" "$GP_STAT_MODE" "falls back to ls when device has no stat"

gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "0123456789"
photo=/sdcard/DCIM/Camera/IMG_20260731_013601.jpg
today="$(date +%Y-%m-%d)"
assert_eq "10"      "$(gp_remote_stat "$photo" 2>/dev/null | cut -f1)" "ls -l yields the size"
assert_eq "$today"  "$(gp_remote_stat "$photo" 2>/dev/null | cut -f2)" "ls -l yields the mtime date"

# --- stat mode: a device that does have stat should use it ---
rm -f "$s/no_stat"
gp_probe_stat_mode
assert_eq "stat" "$GP_STAT_MODE" "uses stat when available"
assert_eq "10"     "$(gp_remote_stat "$photo" 2>/dev/null | cut -f1)" "stat yields the size"
assert_eq "$today" "$(gp_remote_stat "$photo" 2>/dev/null | cut -f2)" "stat yields the mtime date"
touch "$s/no_stat"

# A missing camera dir must fail loudly rather than silently pulling nothing.
# This is the regression test for exit-status probing: adb shell does not
# propagate exit codes, so a probe written as `if adb shell ls "$c"` accepts
# every candidate and returns the first one unconditionally. The stub emulates
# that non-propagation, so this assertion fails against such a probe.
rm -rf "$s/fs/sdcard/DCIM"
gp_probe_camera_dir >/dev/null 2>&1; assert_nonzero $? "rc 1 when no camera dir exists"
assert_eq "" "$(gp_probe_camera_dir 2>/dev/null)" "prints nothing when no camera dir exists"

gp_test_summary
