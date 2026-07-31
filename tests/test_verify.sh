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

# An empty read must not pass as a valid hash.
gp_scenario_add_photo "$s" "empty.jpg" ""
rm -f "$s/no_execout"
gp_remote_hash /sdcard/DCIM/Camera/empty.jpg >/dev/null 2>&1
assert_nonzero $? "hash of an empty read is rejected"

# Differing content must produce differing hashes.
printf 'md5\n' > "$s/hashtool"
gp_hash_setup
printf 'tampered' > "$local_copy"
if [[ "$(gp_local_hash "$local_copy")" != "$(gp_remote_hash "$remote")" ]]; then
    assert_ok 0 "mismatched content yields mismatched hashes"
else
    assert_ok 1 "mismatched content yields mismatched hashes"
fi

gp_test_summary
