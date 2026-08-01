#!/usr/bin/env bash
# FIX 4: Ctrl-C must stop the run, not just clean staging and keep looping.
# `trap "rm -rf '$GP_STAGING'" EXIT INT TERM` (no `exit` inside it) fires on
# INT, deletes staging, and returns control to whatever statement was
# interrupted -- the pull loop then CONTINUES with staging gone, so every
# remaining file fails at gate 1, and the same trap fires again at EXIT.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

# --- deterministic check: the installed trap itself must exit ---
# Traps are shell-global (not scoped to gp_run), so after one gp_run call the
# INT/TERM handlers it just installed are inspectable directly with `trap -p`.
# This is what actually runs when Ctrl-C arrives -- checking its text is a
# faithful, non-racy proxy for the runtime behaviour, unlike delivering a
# real signal at an unpredictable point in a subprocess.
gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
GLASS_PULL_STATE="$s/state"
GP_DEST_ROOT="$s/dest"
GP_DRY_RUN=1
gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "content"
gp_run >/dev/null 2>&1 || true

assert_eq "1" "$(trap -p INT  | grep -c 'exit 130')" "INT handler exits (130) instead of only cleaning up"
assert_eq "1" "$(trap -p TERM | grep -c 'exit 143')" "TERM handler exits (143) instead of only cleaning up"
assert_eq "1" "$(trap -p INT  | grep -c 'GP_STAGING')" "INT handler still cleans up staging"
assert_eq "1" "$(trap -p TERM | grep -c 'GP_STAGING')" "TERM handler still cleans up staging"
rm -rf "$s"

# --- end-to-end: a real SIGINT to the CLI subprocess actually stops it ---
# Best-effort (signal timing isn't exact), but a large file count gives a
# comfortable window between preflight/probe and loop completion, and the
# assertions below hold regardless of exactly which file was in flight:
# rc 130, and no final "N pulled" summary line (proof the loop did not run
# to completion after being interrupted).
gp_scenario_new >/dev/null
s2="$GP_STUB_DIR"
cli="$(cd "$(dirname "$0")/.." && pwd)/glass-pull"
for i in $(seq -w 1 40); do
    gp_scenario_add_photo "$s2" "IMG_20260731_0${i}601.jpg" "content-$i"
done
GLASS_PULL_STATE="$s2/state" "$cli" --dest "$s2/dest" >"$s2/out" 2>"$s2/err" &
pid=$!
kill -INT "$pid" 2>/dev/null
wait "$pid"
rc=$?
assert_eq "130" "$rc" "SIGINT to the CLI subprocess yields rc 130"
assert_eq "0" "$(grep -c 'pulled,.*already had,.*failed' "$s2/err" 2>/dev/null || printf '0\n')" \
    "interrupted run prints no completion summary -- it did not run to the end"
rm -rf "$s2"

gp_test_summary
