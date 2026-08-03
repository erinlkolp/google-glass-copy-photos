#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_is_media "IMG_20260731_013601.jpg"; assert_ok $? "jpg is media"
gp_is_media "IMG_20260731_013601.JPG"; assert_ok $? "uppercase JPG is media"
gp_is_media "clip.mp4";  assert_ok $? "mp4 is media"
gp_is_media "clip.3gp";  assert_ok $? "3gp is media"
gp_is_media "shot.png";  assert_ok $? "png is media"
gp_is_media "thumbs.db"; assert_nonzero $? "db is not media"
gp_is_media "notes.txt"; assert_nonzero $? "txt is not media"
gp_is_media "jpg";       assert_nonzero $? "bare 'jpg' is not media"

# --- gp_date_from_name ---
# Real Glass convention, confirmed on device 2026-07-31.
assert_eq "2026-07-31" "$(gp_date_from_name 'IMG_20260731_013601.jpg')" "parses real IMG_ filename"
assert_eq "2026-07-30" "$(gp_date_from_name 'IMG_20260730_233901.jpg')" "parses another real filename"
assert_eq "2026-01-05" "$(gp_date_from_name 'IMG_20260105_090000.jpg')" "parses leading zeros"
# Unanchored, so the older bare shape works too.
assert_eq "2026-07-31" "$(gp_date_from_name '20260731_142233_001.jpg')" "parses unprefixed filename"
assert_eq "" "$(gp_date_from_name 'IMG_random.jpg')"       "no date in arbitrary name"
assert_eq "" "$(gp_date_from_name 'IMG_20261331_142233.jpg')" "rejects month 13"
assert_eq "" "$(gp_date_from_name 'IMG_20260732_142233.jpg')" "rejects day 32"
assert_eq "" "$(gp_date_from_name 'IMG_20260731.jpg')"     "rejects missing time part"

gp_date_from_name 'IMG_20260731_013601.jpg' >/dev/null; assert_ok $? "rc 0 on parse"
gp_date_from_name 'nope.jpg' >/dev/null 2>&1;           assert_nonzero $? "rc 1 on no parse"

# --- gp_dest_path ---
assert_eq "/r/2026/2026-07-31/a.jpg" "$(gp_dest_path /r 2026-07-31 a.jpg)" "dated path"
assert_eq "/r/unfiled/a.jpg"         "$(gp_dest_path /r '' a.jpg)"         "undated goes to unfiled"

# --- gp_unique_path ---
tmp="$(mktemp -d)"
assert_eq "$tmp/a.jpg" "$(gp_unique_path "$tmp/a.jpg")" "free path unchanged"
touch "$tmp/a.jpg"
assert_eq "$tmp/a-1.jpg" "$(gp_unique_path "$tmp/a.jpg")" "first collision gets -1"
touch "$tmp/a-1.jpg"
assert_eq "$tmp/a-2.jpg" "$(gp_unique_path "$tmp/a.jpg")" "second collision gets -2"
touch "$tmp/noext"
assert_eq "$tmp/noext-1" "$(gp_unique_path "$tmp/noext")" "extensionless collision"
rm -rf "$tmp"

gp_test_summary
