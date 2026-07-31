#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
trap 'rm -rf "$s"' EXIT

gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "hello glass"
remote=/sdcard/DCIM/Camera/IMG_20260731_013601.jpg
local_copy="$s/local.jpg"
printf 'hello glass' > "$local_copy"

# Default scenario mirrors the real device: md5 only.
gp_hash_setup
assert_eq "md5"    "$GP_HASH_TOOL"  "picks up device md5"
assert_eq "md5sum" "$GP_LOCAL_HASH" "pairs md5 with local md5sum"

want="$(md5sum "$local_copy" | awk '{print $1}')"
assert_eq "$want" "$(gp_local_hash "$local_copy")" "local hash matches md5sum"
assert_eq "$want" "$(gp_remote_hash "$remote")"    "remote hash matches for identical content"

# No device hash tool: must fall back to exec-out, NOT to a size check.
printf 'none\n' > "$s/hashtool"
gp_hash_setup
assert_eq "" "$GP_HASH_TOOL" "no device hash tool detected"
assert_eq "sha1sum" "$GP_LOCAL_HASH" "defaults to sha1sum with no device tool"
want_sha="$(sha1sum "$local_copy" | awk '{print $1}')"
assert_eq "$want_sha" "$(gp_remote_hash "$remote")" "exec-out fallback still produces a correct hash"

# Neither path available: verification must fail, not fake success.
touch "$s/no_execout"
gp_remote_hash "$remote" >/dev/null 2>&1
assert_nonzero $? "rc 1 when device hash and exec-out both unavailable"
assert_eq "" "$(gp_remote_hash "$remote" 2>/dev/null)" "prints nothing when it cannot verify"

# An empty read must not pass as a valid hash — FALLBACK path.
gp_scenario_add_photo "$s" "empty.jpg" ""
rm -f "$s/no_execout"
gp_remote_hash /sdcard/DCIM/Camera/empty.jpg >/dev/null 2>&1
assert_nonzero $? "hash of an empty read is rejected (fallback path)"

# ...and on the DEVICE-TOOL path, which is the only branch that runs on real
# hardware. A guard present only in the fallback protects nothing in production.
printf 'md5\n' > "$s/hashtool"
gp_hash_setup
assert_eq "md5" "$GP_HASH_TOOL" "device tool selected for the device-path check"
gp_remote_hash /sdcard/DCIM/Camera/empty.jpg >/dev/null 2>&1
assert_nonzero $? "hash of an empty read is rejected (device-tool path)"
assert_eq "" "$(gp_remote_hash /sdcard/DCIM/Camera/empty.jpg 2>/dev/null)" "device-tool path prints nothing for an empty read"

# Garbage from the device must not be accepted as a hash. Glass's legacy adb
# shell protocol multiplexes device stderr onto local stdout, so a local
# 2>/dev/null does NOT suppress device-side error text — it arrives where the
# hash was expected. Without a shape check it would be returned as a hash.
# NOTE both markers. `hash_garbage` blinds only the device-tool branch, so with
# exec-out still open gp_remote_hash correctly rejects the garbage and then
# legitimately RECOVERS through the fallback, returning a valid hash with rc 0.
# That recovery is desirable behaviour, not a failure — so to test the shape
# check in isolation the fallback must also be closed. Asserting rc 1 with
# exec-out available would be asserting against correct behaviour.
touch "$s/hash_garbage"
touch "$s/no_execout"
gp_remote_hash "$remote" >/dev/null 2>&1
assert_nonzero $? "device error text is rejected, not returned as a hash"
assert_eq "" "$(gp_remote_hash "$remote" 2>/dev/null)" "prints nothing when the device returns garbage"

# With the fallback open again, the same garbage must be rejected AND recovered.
rm -f "$s/no_execout"
assert_eq "$want" "$(gp_remote_hash "$remote" 2>/dev/null)" "garbage on the device path recovers via exec-out"
rm -f "$s/hash_garbage"

# The device tool must actually be PREFERRED. Without this, deleting the device
# branch entirely would go unnoticed and every photo would pay a second full USB
# read through exec-out. The stub logs every invocation.
: > "$s/log"
gp_remote_hash "$remote" >/dev/null 2>&1
assert_eq "0" "$(grep -c 'exec-out' "$s/log")" "device tool is preferred over exec-out"
assert_nonzero "$(grep -c 'shell md5' "$s/log")" "device tool was actually invoked"

# Differing content must produce differing hashes. Use an EQUAL-LENGTH tamper:
# a differing-length one would also pass a mere size comparison, which is
# exactly the degradation this whole gate exists to prevent.
printf 'md5\n' > "$s/hashtool"
gp_hash_setup
printf 'hellx glass' > "$local_copy"   # same 11 bytes as "hello glass"
assert_eq "11" "$(stat -c %s "$local_copy")" "tamper is the same length as the original"
if [[ "$(gp_local_hash "$local_copy")" != "$(gp_remote_hash "$remote")" ]]; then
    assert_ok 0 "equal-length tamper yields mismatched hashes"
else
    assert_ok 1 "equal-length tamper yields mismatched hashes"
fi

gp_test_summary
