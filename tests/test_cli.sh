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

gp_test_summary
