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

gp_test_summary
