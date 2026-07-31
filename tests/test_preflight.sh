#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
trap 'rm -rf "$s"' EXIT

gp_preflight 2>/dev/null; assert_ok $? "one authorized device passes"

printf 'List of devices attached\n' > "$s/devices"
gp_preflight 2>/dev/null; assert_nonzero $? "no devices fails"
assert_eq "1" "$(gp_preflight 2>&1 >/dev/null | grep -ci 'no device')" "no-device message names the problem"

printf 'List of devices attached\nGLASS0001\tunauthorized\n' > "$s/devices"
gp_preflight 2>/dev/null; assert_nonzero $? "unauthorized device fails"
assert_eq "1" "$(gp_preflight 2>&1 >/dev/null | grep -ci 'unauthorized')" "unauthorized message names the problem"

printf 'List of devices attached\nGLASS0001\toffline\n' > "$s/devices"
gp_preflight 2>/dev/null; assert_nonzero $? "offline device fails"

printf 'List of devices attached\nGLASS0001\tdevice\nPHONE0002\tdevice\n' > "$s/devices"
gp_preflight 2>/dev/null; assert_nonzero $? "two devices fails"
assert_eq "1" "$(gp_preflight 2>&1 >/dev/null | grep -ci 'more than one')" "multi-device message names the problem"

gp_test_summary
