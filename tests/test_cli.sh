#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_parse_args; assert_ok $? "no args is valid"
assert_eq "1" "$GP_DELETE"  "delete defaults on"
assert_eq "0" "$GP_DRY_RUN" "dry-run defaults off"

gp_parse_args --no-delete >/dev/null 2>&1
assert_eq "0" "$GP_DELETE" "--no-delete clears delete"

gp_parse_args --dry-run >/dev/null 2>&1
assert_eq "1" "$GP_DRY_RUN" "--dry-run sets dry run"

gp_parse_args --dest /tmp/x >/dev/null 2>&1
assert_eq "/tmp/x" "$GP_DEST_ROOT" "--dest overrides destination"

gp_parse_args --bogus >/dev/null 2>&1; assert_nonzero $? "unknown flag is rejected"
gp_parse_args --dest  >/dev/null 2>&1; assert_nonzero $? "--dest without a value is rejected"

# A following flag is not a directory. Without this check, --dest --dry-run
# silently writes photos into a directory literally named "--dry-run".
# NOTE: do not assert GP_DEST_ROOT is empty here — gp_parse_args re-applies the
# ~/Pictures/Glass default on every call, so an empty check would pass for the
# wrong reason. Assert the flag was not swallowed as a path instead.
gp_parse_args --dest --dry-run >/dev/null 2>&1; assert_nonzero $? "--dest followed by a flag is rejected"
if [[ "$GP_DEST_ROOT" == "--dry-run" ]]; then
    assert_ok 1 "--dest did not consume the following flag as a directory"
else
    assert_ok 0 "--dest did not consume the following flag as a directory"
fi

assert_eq "1" "$(gp_usage | grep -c -- '--dry-run')" "usage documents --dry-run"

# --dry-run must touch neither side.
gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
GLASS_PULL_STATE="$s/state"; export GLASS_PULL_STATE
trap 'rm -rf "$s"' EXIT
GP_DEST_ROOT="$s/dest"; GP_DRY_RUN=1; GP_DELETE=1
gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "content"
gp_run >/dev/null 2>&1 || true
assert_missing "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013601.jpg" "dry run writes nothing locally"
gp_stub_deleted "$s" "IMG_20260731_013601.jpg"; assert_nonzero $? "dry run deletes nothing"
gp_index_has "IMG_20260731_013601.jpg"; assert_nonzero $? "dry run does not touch the index"

# --- Blocker 1 regression: run the CLI as a real subprocess ---
# Every assertion above sources glass-pull and calls gp_run directly, which
# never exercises gp_main's `set -euo pipefail` — that is exactly how a
# pipefail-propagated exit 127 in gp_probe_stat_mode / gp_run's `names=` line
# killed the script stone dead (rc 127, zero output) while all 137 sourced
# assertions stayed green. Users run `glass-pull`, not `source glass-pull`, so
# this test does the same: exec the file as a child process.
gp_scenario_new >/dev/null
s6="$GP_STUB_DIR"
gp_scenario_add_photo "$s6" "IMG_20260731_013601.jpg" "content"
cli="$(cd "$(dirname "$0")/.." && pwd)/glass-pull"
out="$(GLASS_PULL_STATE="$s6/state" "$cli" --dry-run --dest "$s6/dest" 2>&1)"
rc=$?
assert_ok "$rc" "CLI run as a subprocess (./glass-pull --dry-run) exits 0"
assert_eq "1" "$(printf '%s\n' "$out" | grep -c 'would pull and delete: IMG_20260731_013601.jpg')" \
    "CLI subprocess prints the expected would-pull-and-delete line"
rm -rf "$s6"

gp_test_summary
