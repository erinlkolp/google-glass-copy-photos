#!/usr/bin/env bash
# Runs every tests/test_*.sh in its own process, aggregates results.
cd "$(dirname "$0")" || exit 1

fail=0
for t in test_*.sh; do
    [[ -e "$t" ]] || continue
    printf '%s\n' "$t"
    bash "$t" || fail=1
done

if [[ $fail -eq 0 ]]; then
    printf '\nALL PASS\n'
else
    printf '\nFAILURES\n'
fi
exit $fail
