#!/usr/bin/env bash
# Minimal assertion helpers. No external test framework.

GP_TESTS_RUN=0
GP_TESTS_FAILED=0

assert_eq() {
    local expected="$1" actual="$2" msg="${3:-}"
    GP_TESTS_RUN=$((GP_TESTS_RUN + 1))
    if [[ "$expected" == "$actual" ]]; then
        printf '  ok   %s\n' "$msg"
    else
        GP_TESTS_FAILED=$((GP_TESTS_FAILED + 1))
        printf '  FAIL %s\n         expected: [%s]\n         actual:   [%s]\n' \
            "$msg" "$expected" "$actual"
    fi
}

assert_ok() {
    local msg="$2"
    GP_TESTS_RUN=$((GP_TESTS_RUN + 1))
    if [[ "$1" -eq 0 ]]; then
        printf '  ok   %s\n' "$msg"
    else
        GP_TESTS_FAILED=$((GP_TESTS_FAILED + 1))
        printf '  FAIL %s (expected rc 0, got %s)\n' "$msg" "$1"
    fi
}

assert_nonzero() {
    local msg="$2"
    GP_TESTS_RUN=$((GP_TESTS_RUN + 1))
    if [[ "$1" -ne 0 ]]; then
        printf '  ok   %s\n' "$msg"
    else
        GP_TESTS_FAILED=$((GP_TESTS_FAILED + 1))
        printf '  FAIL %s (expected nonzero rc, got 0)\n' "$msg"
    fi
}

assert_exists() {
    local path="$1" msg="$2"
    GP_TESTS_RUN=$((GP_TESTS_RUN + 1))
    if [[ -e "$path" ]]; then
        printf '  ok   %s\n' "$msg"
    else
        GP_TESTS_FAILED=$((GP_TESTS_FAILED + 1))
        printf '  FAIL %s (missing: %s)\n' "$msg" "$path"
    fi
}

assert_missing() {
    local path="$1" msg="$2"
    GP_TESTS_RUN=$((GP_TESTS_RUN + 1))
    if [[ ! -e "$path" ]]; then
        printf '  ok   %s\n' "$msg"
    else
        GP_TESTS_FAILED=$((GP_TESTS_FAILED + 1))
        printf '  FAIL %s (should not exist: %s)\n' "$msg" "$path"
    fi
}

gp_test_summary() {
    printf '  --- %d run, %d failed\n' "$GP_TESTS_RUN" "$GP_TESTS_FAILED"
    [[ $GP_TESTS_FAILED -eq 0 ]]
}
