#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

GLASS_PULL_STATE="$(mktemp -d)"
export GLASS_PULL_STATE
trap 'rm -rf "$GLASS_PULL_STATE"' EXIT

assert_eq "$GLASS_PULL_STATE/pulled.tsv" "$(gp_index_path)" "index path honours GLASS_PULL_STATE"

gp_index_has "a.jpg"; assert_nonzero $? "empty index reports nothing present"

gp_index_add "a.jpg" 1234 "deadbeef" "/dest/2026/2026-07-31/a.jpg"
assert_exists "$(gp_index_path)" "index file created on first add"
gp_index_has "a.jpg"; assert_ok      $? "added file is present"
gp_index_has "b.jpg"; assert_nonzero $? "unrelated file is absent"

# Substring must not count as a match: the lookup is whole-field.
gp_index_has "a.jp"; assert_nonzero $? "prefix does not match"
gp_index_has "jpg";  assert_nonzero $? "suffix does not match"

gp_index_add "b.jpg" 99 "cafe" "/dest/unfiled/b.jpg"
assert_eq "2" "$(wc -l < "$(gp_index_path)")" "one row per add"
assert_eq "a.jpg"    "$(head -1 "$(gp_index_path)" | cut -f1)" "column 1 is the name"
assert_eq "1234"     "$(head -1 "$(gp_index_path)" | cut -f2)" "column 2 is the size"
assert_eq "deadbeef" "$(head -1 "$(gp_index_path)" | cut -f3)" "column 3 is the hash"
assert_eq "/dest/2026/2026-07-31/a.jpg" "$(head -1 "$(gp_index_path)" | cut -f4)" "column 4 is the path"

gp_test_summary
