# glass-pull Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A shell script that pulls camera media off a Google Glass over adb, files it by date on the local disk, and deletes each device copy only after the local copy is cryptographically verified.

**Architecture:** A single bash script, `glass-pull`, holding all functions with a `main` guard at the bottom so tests can source it and call functions directly. All device interaction goes through `adb`, which tests replace with a stub earlier on `PATH`. State is one TSV index under `~/.local/state/glass-pull/`.

**Tech Stack:** bash 4+, `adb` (platform-tools 1.0.41 at `/home/ekolp/Android/Sdk/platform-tools/adb`), GNU coreutils. No test framework dependency — the harness is plain bash.

## Global Constraints

- Target device, **probed 2026-07-31, not assumed**: Glass on community AOSP 5.1.1, serial `0123456789ABCDEF`, `model:Glass_1`.
- **The device has only `/system/bin/md5`.** No `sha1sum`, no `md5sum`, no `busybox`, no `toybox`. Output shape is `<hash>  <path>`, same as `md5sum`. Local counterpart is `md5sum`.
- **`stat` does not exist on the device** (`/system/bin/sh: stat: not found`). Size and mtime both come from parsing `ls -l`.
- Android toolbox `ls -l` format — note there is **no link-count column**, unlike GNU `ls`:
  `-rw-rw-r-- root     sdcard_rw  645953 2026-07-31 01:36 IMG_20260731_013601.jpg`
  Field 4 = size, field 5 = `YYYY-MM-DD` mtime, field 6 = `HH:MM`, field 7 = name.
- **Real filenames are `IMG_YYYYMMDD_HHMMSS.jpg`** — prefixed, no trailing counter. Date extraction must therefore match an 8-digit date plus 6-digit time *anywhere* in the name, never anchored to the start.
- Camera dir is `/sdcard/DCIM/Camera` (9 photos at time of probe). `/sdcard/DCIM/100ANDRO` also exists but is empty; probe order must reach `Camera` first.
- `set -euo pipefail` goes **inside `gp_main`**, never at file scope. File-scope `set -e` breaks sourcing from tests.
- Every function is prefixed `gp_`.
- Use `adb exec-out` for any data that must survive intact. `adb shell` performs CRLF translation and corrupts binary output.
- Pipe every `adb shell` text result through `tr -d '\r'` before parsing.
- **`adb shell` does not propagate exit codes on this device.** Verified 2026-07-31: `adb shell ls /nonexistent` returns 0, and `adb shell exit 42` returns 0. Never branch on the exit status of an `adb shell` command — decide by inspecting its output. This does NOT apply to `adb pull`, which is a file-sync operation and does return meaningful exit codes; the deletion gate depends on that. The test stub must emulate the non-propagation, or it is more capable than the hardware and will mask exactly this class of bug.
- `adbd` on this device runs as **root** (`uid=0`). `/system` is mounted read-only, which is the only reason a stray write there fails. Never issue destructive `adb shell` commands against anything outside the camera directory.
- Never overwrite an existing local file. Collisions get a numeric suffix.
- A device file is deleted only when, **within the current run**: `adb pull` exited zero, the size gate passed, the hash gate passed, and the move into the final destination succeeded. No state from a previous run may authorize a deletion.
- Verification never degrades to a size-only check. If no hash path is available, the run drops to no-delete mode and says so.
- Media extensions, matched case-insensitively: `.jpg`, `.jpeg`, `.png`, `.mp4`, `.3gp`.
- Index lookups key on **filename only**. Size and hash are recorded but not used to decide whether to skip — obtaining a remote hash for every file on every run would defeat the point of an incremental sync.
- Default destination `~/Pictures/Glass`, overridable by `--dest`. Default state dir `~/.local/state/glass-pull`, overridable by the `GLASS_PULL_STATE` environment variable (tests rely on this).
- **`gp_scenario_new` must be called as a plain statement, never as `s="$(gp_scenario_new)"`.** Command substitution runs it in a subshell, discarding its `export GP_STUB_DIR` and its `PATH` prepend — which leaves `adb` bound to the REAL adb and points the tests at REAL hardware. Task 7's tests delete files, so this failure mode destroys data while reporting a green suite. The correct idiom, used everywhere:

  ```bash
  gp_scenario_new >/dev/null
  s="$GP_STUB_DIR"
  ```

  `gp_scenario_new` guards itself twice: a `$BASH_SUBSHELL` check that fires before it does any work, and an adb-resolution backstop. The subshell check is the load-bearing one — a `command -v adb` test alone cannot catch this, because inside the subshell adb *does* resolve to the stub; the PATH simply never escapes. Note also that plain `exit` inside `$( )` terminates only the subshell, which is why the guard signals `$$`. Never weaken or remove either check.

---

### Task 1: Test harness and media filter

**Files:**
- Create: `glass-pull`
- Create: `tests/helpers.sh`
- Create: `tests/run.sh`
- Create: `tests/test_filing.sh`
- Create: `.gitignore`

**Interfaces:**
- Consumes: nothing
- Produces: `gp_is_media NAME` → returns 0 if the name has a media extension, 1 otherwise. The sourcing contract: `GLASS_PULL_SOURCE_ONLY=1 source ./glass-pull` defines all functions without running anything.

- [ ] **Step 1: Write the failing test**

Create `tests/helpers.sh`:

```bash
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
```

Create `tests/run.sh`:

```bash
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
```

Create `tests/test_filing.sh`:

```bash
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
```

Create `.gitignore`:

```
tests/tmp/
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `glass-pull: No such file or directory`

- [ ] **Step 3: Write minimal implementation**

Create `glass-pull`:

```bash
#!/usr/bin/env bash
# glass-pull — copy camera media off a Google Glass over adb.
# See docs/superpowers/specs/2026-07-31-glass-pull-design.md
#
# NOTE: `set -euo pipefail` lives inside gp_main, not at file scope, so that
# tests can source this file to get at the functions.

gp_is_media() {
    local name="${1,,}"
    case "$name" in
        *.jpg|*.jpeg|*.png|*.mp4|*.3gp) return 0 ;;
        *) return 1 ;;
    esac
}

gp_main() {
    set -euo pipefail
    printf 'not implemented\n' >&2
    return 1
}

if [[ -z "${GLASS_PULL_SOURCE_ONLY:-}" ]]; then
    gp_main "$@"
fi
```

- [ ] **Step 4: Run test to verify it passes**

Run: `chmod +x glass-pull tests/run.sh && bash tests/run.sh`
Expected: PASS — `test_filing.sh` reports `0 failed`, then `ALL PASS`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/helpers.sh tests/run.sh tests/test_filing.sh .gitignore
git commit -m "Add test harness and media extension filter"
```

---

### Task 2: Date parsing and destination paths

**Files:**
- Modify: `glass-pull` (add three functions above `gp_main`)
- Modify: `tests/test_filing.sh` (append cases before `gp_test_summary`)

**Interfaces:**
- Consumes: `gp_is_media` (Task 1)
- Produces:
  - `gp_date_from_name NAME` → prints `YYYY-MM-DD` and returns 0, or prints nothing and returns 1 when the name has no valid embedded date
  - `gp_dest_path ROOT DATE NAME` → prints the full destination path. Empty `DATE` yields `ROOT/unfiled/NAME`
  - `gp_unique_path PATH` → prints `PATH` if free, otherwise `PATH` with `-1`, `-2`, … inserted before the extension

The real convention is `IMG_20260731_013601.jpg`. The match is deliberately unanchored so it also handles the bare `20260731_013601_001.jpg` shape without a second code path.

- [ ] **Step 1: Write the failing test**

Append to `tests/test_filing.sh`, immediately before the `gp_test_summary` line:

```bash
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_date_from_name: command not found`

- [ ] **Step 3: Write minimal implementation**

Add to `glass-pull`, above `gp_main`:

```bash
# Extracts YYYY-MM-DD from the 8-digit date + 6-digit time embedded in Glass
# filenames, e.g. IMG_20260731_013601.jpg. Unanchored on purpose: the device
# uses an IMG_ prefix, but older tooling produced bare 20260731_013601_001.jpg.
# Returns 1 when the name carries no valid date, so callers fall through to the
# mtime and then to unfiled/ rather than inventing a date.
gp_date_from_name() {
    local name="$1"
    [[ "$name" =~ ([0-9]{4})([0-9]{2})([0-9]{2})_[0-9]{6} ]] || return 1
    local y="${BASH_REMATCH[1]}" m="${BASH_REMATCH[2]}" d="${BASH_REMATCH[3]}"
    (( 10#$m >= 1 && 10#$m <= 12 )) || return 1
    (( 10#$d >= 1 && 10#$d <= 31 )) || return 1
    printf '%s-%s-%s\n' "$y" "$m" "$d"
}

gp_dest_path() {
    local root="$1" date="$2" name="$3"
    if [[ -z "$date" ]]; then
        printf '%s/unfiled/%s\n' "$root" "$name"
    else
        printf '%s/%s/%s/%s\n' "$root" "${date%%-*}" "$date" "$name"
    fi
}

# Never overwrite. Insert -1, -2, ... before the extension until free.
gp_unique_path() {
    local path="$1"
    if [[ ! -e "$path" ]]; then
        printf '%s\n' "$path"
        return 0
    fi
    local dir base stem ext n=1
    dir="$(dirname "$path")"
    base="$(basename "$path")"
    if [[ "$base" == *.* ]]; then
        stem="${base%.*}"
        ext=".${base##*.}"
    else
        stem="$base"
        ext=""
    fi
    while [[ -e "$dir/$stem-$n$ext" ]]; do
        n=$((n + 1))
    done
    printf '%s/%s-%s%s\n' "$dir" "$stem" "$n" "$ext"
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_filing.sh` reports `0 failed`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_filing.sh
git commit -m "Add date parsing and destination path construction"
```

---

### Task 3: The index

**Files:**
- Modify: `glass-pull` (add three functions above `gp_main`)
- Create: `tests/test_index.sh`

**Interfaces:**
- Consumes: nothing
- Produces:
  - `gp_index_path` → prints the index file path, honouring `GLASS_PULL_STATE`
  - `gp_index_has NAME` → returns 0 if `NAME` appears in column 1
  - `gp_index_add NAME SIZE HASH LOCAL_PATH` → appends a row, creating the state dir; returns 0

- [ ] **Step 1: Write the failing test**

Create `tests/test_index.sh`:

```bash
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_index_path: command not found`

- [ ] **Step 3: Write minimal implementation**

Add to `glass-pull`, above `gp_main`:

```bash
gp_index_path() {
    printf '%s/pulled.tsv\n' "${GLASS_PULL_STATE:-$HOME/.local/state/glass-pull}"
}

# Lookup is by filename only. Hashing every remote file on every run to key on
# content would defeat the point of an incremental sync.
gp_index_has() {
    local name="$1" idx
    idx="$(gp_index_path)"
    [[ -f "$idx" ]] || return 1
    cut -f1 "$idx" | grep -Fxq -- "$name"
}

gp_index_add() {
    local name="$1" size="$2" hash="$3" path="$4" idx
    idx="$(gp_index_path)"
    mkdir -p "$(dirname "$idx")"
    printf '%s\t%s\t%s\t%s\t%s\n' \
        "$name" "$size" "$hash" "$path" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$idx"
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_index.sh` reports `0 failed`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_index.sh
git commit -m "Add pulled-file index"
```

---

### Task 4: Stub adb and preflight

**Files:**
- Create: `tests/stub/adb`
- Create: `tests/scenario.sh`
- Create: `tests/test_preflight.sh`
- Modify: `glass-pull` (add logging helpers and `gp_preflight`)

**Interfaces:**
- Consumes: nothing
- Produces:
  - `gp_info MSG`, `gp_warn MSG` → write to stderr; `gp_die MSG` → writes to stderr and returns 1
  - `gp_preflight` → returns 0 when exactly one device is attached in state `device`; otherwise writes a specific message and returns 1
  - Test-side, in `tests/scenario.sh`: `gp_scenario_new` → creates a scenario dir, exports `GP_STUB_DIR`, prepends `tests/stub` to `PATH`, prints the dir; `gp_scenario_add_photo DIR NAME [CONTENT]`; `gp_stub_deleted DIR NAME` → 0 if the stub was asked to `rm` that file

The stub reads scenario state from `$GP_STUB_DIR`:

| File | Meaning |
|---|---|
| `devices` | verbatim output for `adb devices` |
| `fs/` | fake device filesystem root; `/sdcard/x` → `$GP_STUB_DIR/fs/sdcard/x` |
| `hashtool` | which hash tool the device pretends to have; `none` means none |
| `no_stat` | if present, `adb shell stat` fails, forcing the `ls -l` path |
| `fail_pull` | newline-separated basenames whose `adb pull` exits 1 |
| `corrupt_pull` | newline-separated basenames that pull with wrong content of the SAME length |
| `truncate_pull` | newline-separated basenames that pull SHORTER than the device reports |
| `no_execout` | if present, `adb exec-out` fails |
| `hash_garbage` | if present, the hash branch emits device error text instead of a hash |
| `no_size` | if present, `ls -l` emits nothing, simulating no usable size source |
| `log` | appended with every invocation's arguments |

The stub's `ls -l` emits **Android toolbox format**, which has no link-count column. Getting this wrong shifts every field by one and is the single most likely way for these tests to pass against a lie.

- [ ] **Step 1: Write the failing test**

Create `tests/scenario.sh`:

```bash
#!/usr/bin/env bash
# Builds a fake-device scenario and puts the stub adb on PATH.

# MUST be called as a plain statement, never as `s="$(gp_scenario_new)"`.
# Command substitution runs the function in a SUBSHELL, so the export of
# GP_STUB_DIR and the PATH prepend below would be discarded — leaving `adb` bound
# to the REAL adb and the tests silently driving REAL hardware. Task 7's tests
# delete files. Read GP_STUB_DIR after calling instead:
#     gp_scenario_new
#     s="$GP_STUB_DIR"
gp_scenario_new() {
    local dir stubdir resolved

    # Primary guard: detect being invoked inside a subshell BEFORE doing any
    # work. $BASH_SUBSHELL is 0 at top level and >0 inside $( ), so this catches
    # the failure mode reliably. A resolved-adb check alone is NOT sufficient:
    # inside the subshell, `command -v adb` already sees the just-modified PATH
    # and resolves "correctly", even though that PATH never escapes. The bug
    # only surfaces a statement later, in the caller.
    if [[ "$BASH_SUBSHELL" -gt 0 ]]; then
        printf 'FATAL: gp_scenario_new was called inside a subshell (e.g. $( )).\n' >&2
        printf 'Its export of GP_STUB_DIR/PATH would never reach the calling script,\n' >&2
        printf 'so tests could silently fall through to the real adb and real Glass.\n' >&2
        printf 'Call it as a plain statement: gp_scenario_new >/dev/null; s="$GP_STUB_DIR"\n' >&2
        # `exit` alone only terminates the command-substitution subshell, which
        # the caller would not notice without `set -e`. $$ still names the
        # top-level script's PID from inside a subshell (unlike $BASHPID), so
        # signal it directly to make this a real hard stop.
        #
        # KILL, not TERM: gp_run installs `trap ... EXIT INT TERM` and traps are
        # shell-global, so after any gp_run call a TERM here would be CAUGHT and
        # the script would carry on — degrading this hard stop to a warning in
        # the one test file that actually deletes. KILL cannot be trapped.
        kill -KILL "$$" 2>/dev/null
        exit 1
    fi

    dir="$(mktemp -d)"
    mkdir -p "$dir/fs/sdcard/DCIM/Camera"
    mkdir -p "$dir/fs/sdcard/DCIM/100ANDRO"   # exists but empty, as on the real device
    mkdir -p "$dir/fs/system/bin"
    printf 'placeholder\n' > "$dir/fs/system/build.prop"
    # Default to the real device's situation: md5 only, no stat.
    printf 'md5\n' > "$dir/hashtool"
    touch "$dir/no_stat"
    printf 'List of devices attached\nGLASS0001\tdevice\n' > "$dir/devices"
    : > "$dir/log"

    GP_STUB_DIR="$dir"
    export GP_STUB_DIR
    stubdir="$(cd "$(dirname "${BASH_SOURCE[0]}")/stub" && pwd)"
    PATH="$stubdir:$PATH"
    export PATH

    # Secondary gate: if adb does not resolve into the stub directory, the PATH
    # prepend failed some other way and the next adb call would reach real
    # hardware. Backstop to the subshell check above, not a replacement for it.
    resolved="$(command -v adb || true)"
    if [[ "$resolved" != "$stubdir/adb" ]]; then
        printf 'FATAL: adb resolves to [%s], expected [%s].\n' "$resolved" "$stubdir/adb" >&2
        printf 'Refusing to run tests that could reach real hardware.\n' >&2
        printf 'Did you call gp_scenario_new inside $( )? It must be a plain statement.\n' >&2
        exit 1
    fi

    printf '%s\n' "$dir"
}

# Adds a file to the fake device's camera directory.
# NOTE `${3-...}`, not `${3:-...}`. The colon form substitutes the default on an
# EMPTY argument as well as an unset one, so a deliberate zero-byte fixture
# would silently become a 15-byte file — and the empty-hash guard test would
# assert nothing.
gp_scenario_add_photo() {
    local dir="$1" name="$2" content="${3-photo-$2}"
    printf '%s' "$content" > "$dir/fs/sdcard/DCIM/Camera/$name"
}

# True if the stub was asked to remove this remote basename.
gp_stub_deleted() {
    local dir="$1" name="$2"
    grep -q "^shell rm .*/$name\$" "$dir/log"
}
```

Create `tests/test_preflight.sh`:

```bash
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `tests/stub/adb` does not exist, so `adb: command not found` and `gp_preflight: command not found`

- [ ] **Step 3: Write minimal implementation**

Create `tests/stub/adb` (then `chmod +x tests/stub/adb`):

```bash
#!/usr/bin/env bash
# Fake adb. Serves a scenario from $GP_STUB_DIR. Test-only.
set -uo pipefail

stub="${GP_STUB_DIR:?GP_STUB_DIR is not set}"
printf '%s\n' "$*" >> "$stub/log"

fsroot="$stub/fs"
devpath() { printf '%s%s\n' "$fsroot" "$1"; }

hashtool="$(cat "$stub/hashtool" 2>/dev/null || printf 'md5\n')"

listed() {  # listed <scenario-file> <name>
    [[ -f "$stub/$1" ]] && grep -Fxq -- "$2" "$stub/$1"
}

# Android toolbox `ls -l`: perms owner group size DATE TIME name.
# Note the absence of a link-count column, unlike GNU ls.
emit_long() {
    local f="$1"
    printf -- '-rw-rw-r-- root     sdcard_rw %8s %s %s\n' \
        "$(stat -c %s "$f")" \
        "$(date -d "@$(stat -c %Y "$f")" '+%Y-%m-%d %H:%M')" \
        "$(basename "$f")"
}

case "${1:-}" in
    devices)
        cat "$stub/devices"
        ;;
    shell)
        shift
        case "${1:-}" in
            command)   # command -v <tool>
                # No longer used by gp_probe_hash_tool, which probes by running
                # each candidate rather than by asking whether it exists. Kept
                # because it costs nothing; do not reintroduce an existence-based
                # probe on top of it.
                shift 2
                [[ "$hashtool" != none && "${1:-}" == "${hashtool%% *}" ]] || exit 1
                printf '/system/bin/%s\n' "$1"
                ;;
            ls)
                shift
                long=0; dashd=0
                while [[ "${1:-}" == -* ]]; do
                    case "$1" in
                        -l) long=1 ;;
                        -d) dashd=1 ;;
                    esac
                    shift
                done
                d="$(devpath "$1")"
                # NOTE the `exit 0`: adb shell does not propagate exit codes on
                # the real device, so neither may the stub. A stub that returns
                # nonzero here would let exit-status-based probes pass in tests
                # and fail on hardware.
                [[ -e "$d" ]] || { printf '%s: No such file or directory\n' "$1" >&2; exit 0; }
                # Simulates a device with no usable size source, so the
                # no-size-means-no-delete path can be tested.
                if [[ "$long" -eq 1 && -f "$stub/no_size" ]]; then
                    exit 0
                fi
                if [[ "$dashd" -eq 1 ]]; then
                    printf '%s\n' "$1"
                elif [[ "$long" -eq 1 ]]; then
                    if [[ -d "$d" ]]; then
                        for f in "$d"/*; do [[ -e "$f" ]] && emit_long "$f"; done
                    else
                        emit_long "$d"
                    fi
                else
                    ls "$d"
                fi
                ;;
            rm)
                shift
                rm -f "$(devpath "$1")"
                ;;
            stat)
                # The real device has no stat; scenarios opt in by removing no_stat.
                [[ -f "$stub/no_stat" ]] && {
                    printf '/system/bin/sh: stat: not found\n' >&2; exit 127; }
                shift
                fmt=""
                if [[ "${1:-}" == -c ]]; then shift; fmt="$1"; shift; fi
                stat -c "$fmt" "$(devpath "$1")"
                ;;
            sha1sum|md5sum|md5|busybox|toybox)
                [[ "$hashtool" == none ]] && exit 127
                # Emulate Glass's legacy shell protocol multiplexing device
                # stderr onto local stdout: error text arrives where a hash was
                # expected, and a local 2>/dev/null cannot suppress it.
                if [[ -f "$stub/hash_garbage" ]]; then
                    printf '/system/bin/sh: %s: I/O error\n' "$1"
                    exit 0
                fi
                tool="$1"; shift
                invocation="$tool"
                if [[ "$tool" == busybox || "$tool" == toybox ]]; then
                    tool="$1"; shift
                    invocation="$invocation $tool"
                fi
                # Refuse anything that is not EXACTLY the configured invocation.
                # Without this the stub is MORE capable than the real hardware —
                # it would answer `adb shell sha1sum` on a device whose only
                # hasher is md5, masking a broken probe. The real device returns
                # "not found". Comparing the whole invocation rather than its
                # last word also keeps a bare `md5sum` from answering on a
                # device configured as busybox-only.
                [[ "$invocation" == "$hashtool" ]] || exit 127
                # Device `md5` prints the same shape as md5sum.
                [[ "$tool" == md5 ]] && tool=md5sum
                "$tool" "$(devpath "$1")" | awk '{print $1}'
                ;;
            *) exit 127 ;;
        esac
        ;;
    exec-out)
        shift
        [[ -f "$stub/no_execout" ]] && exit 1
        [[ "${1:-}" == cat ]] || exit 127
        shift
        cat "$(devpath "$1")"
        ;;
    pull)
        shift
        src="$1"; dst="$2"; name="$(basename "$src")"
        if listed fail_pull "$name"; then
            printf 'adb: error: failed to stat remote object\n' >&2
            exit 1
        fi
        if listed truncate_pull "$name"; then
            # Pulls FEWER bytes than the device reports — a link drop
            # mid-transfer. This is the fixture that exercises the size gate;
            # without it the size-mismatch branch has no coverage at all.
            head -c 3 "$(devpath "$src")" > "$dst"
            exit 0
        fi
        if listed corrupt_pull "$name"; then
            # Corrupt with the SAME byte count as the real file. Different-length
            # corruption is caught by the size gate, which shadows the hash gate
            # and leaves it untested — the tests must be able to prove gate 3
            # blocks a deletion on its own.
            src_size="$(stat -c %s "$(devpath "$src")")"
            head -c "$src_size" /dev/zero | tr '\0' 'X' > "$dst"
            exit 0
        fi
        cp "$(devpath "$src")" "$dst"
        ;;
    *) exit 127 ;;
esac
```

Add to `glass-pull`, above `gp_main`:

```bash
gp_info() { printf 'glass-pull: %s\n' "$1" >&2; }
gp_warn() { printf 'glass-pull: warning: %s\n' "$1" >&2; }
gp_die()  { printf 'glass-pull: error: %s\n' "$1" >&2; return 1; }

# Requires exactly one device in state `device`. Each failure mode gets its own
# message so a stuck run is diagnosable without rerunning adb by hand.
gp_preflight() {
    local lines count state
    lines="$(adb devices 2>/dev/null | tr -d '\r' | tail -n +2 | grep -v '^[[:space:]]*$' || true)"

    if [[ -z "$lines" ]]; then
        gp_die "no device attached. Plug in Glass over USB and check the cable carries data."
        return 1
    fi

    count="$(printf '%s\n' "$lines" | wc -l)"
    if [[ "$count" -gt 1 ]]; then
        gp_die "more than one device attached; refusing to guess which one is Glass:"
        printf '%s\n' "$lines" >&2
        return 1
    fi

    state="$(printf '%s\n' "$lines" | awk '{print $2}')"
    case "$state" in
        device) return 0 ;;
        unauthorized)
            gp_die "device is unauthorized. Accept the USB debugging prompt on Glass."
            return 1 ;;
        *)
            gp_die "device is in state '$state', expected 'device'."
            return 1 ;;
    esac
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `chmod +x tests/stub/adb && bash tests/run.sh`
Expected: PASS — `test_preflight.sh` reports `0 failed`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/stub/adb tests/scenario.sh tests/test_preflight.sh
git commit -m "Add adb stub and preflight device checks"
```

---

### Task 5: Device probe

**Files:**
- Modify: `glass-pull` (add five functions and two globals above `gp_main`)
- Create: `tests/test_probe.sh`

**Interfaces:**
- Consumes: `gp_die` (Task 4), stub adb (Task 4)
- Produces:
  - `gp_probe_camera_dir` → prints the camera directory; returns 1 if none found
  - `gp_probe_hash_tool` → prints the device hash command (`md5` on this device) or nothing; returns 1 when none found
  - `gp_local_hash_cmd REMOTE_TOOL` → prints the matching local command (`sha1sum` or `md5sum`); defaults to `sha1sum` for empty input
  - Global `GP_STAT_MODE` ∈ {`stat`, `ls`}, set by `gp_probe_stat_mode`
  - `gp_remote_stat REMOTE_PATH` → prints `<size>\t<YYYY-MM-DD>`; returns 1 if unobtainable. The date field may be empty if unparseable while the size is still good.

`gp_remote_stat` returns both values from one adb call because `ls -l` already carries both, and on this device `ls -l` is the only source — `stat` is absent.

- [ ] **Step 1: Write the failing test**

Create `tests/test_probe.sh`:

```bash
#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
trap 'rm -rf "$s"' EXIT

# Camera must resolve to Camera, not the empty 100ANDRO that also exists.
assert_eq "/sdcard/DCIM/Camera" "$(gp_probe_camera_dir 2>/dev/null)" "finds the camera dir"

# Default scenario mirrors the real device: md5 only.
assert_eq "md5" "$(gp_probe_hash_tool 2>/dev/null)" "finds md5, as on the real device"

printf 'sha1sum\n' > "$s/hashtool"
assert_eq "sha1sum" "$(gp_probe_hash_tool 2>/dev/null)" "prefers sha1sum when present"

# A wrapped tool. The candidate list tries "busybox sha1sum" BEFORE
# "busybox md5sum", so an existence-based probe (`command -v busybox`) would
# wrongly select sha1sum here — busybox exists, but this one has no sha1sum
# applet. Execution-probing is what makes the probe agree with the later
# invocation. This assertion is the regression test for that.
printf 'busybox md5sum\n' > "$s/hashtool"
assert_eq "busybox md5sum" "$(gp_probe_hash_tool 2>/dev/null)" "selects the busybox applet that actually works"

printf 'none\n' > "$s/hashtool"
assert_eq "" "$(gp_probe_hash_tool 2>/dev/null)" "reports nothing when device has no hash tool"
gp_probe_hash_tool >/dev/null 2>&1; assert_nonzero $? "rc 1 when no hash tool"
printf 'md5\n' > "$s/hashtool"

assert_eq "sha1sum" "$(gp_local_hash_cmd sha1sum)"          "sha1sum maps to sha1sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd md5sum)"           "md5sum maps to md5sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd md5)"              "toolbox md5 maps to md5sum"
assert_eq "md5sum"  "$(gp_local_hash_cmd 'busybox md5sum')" "busybox md5sum maps to md5sum"
assert_eq "sha1sum" "$(gp_local_hash_cmd '')"               "empty defaults to sha1sum"

# --- stat mode: the real device has no stat, so ls -l must carry it ---
gp_probe_stat_mode
assert_eq "ls" "$GP_STAT_MODE" "falls back to ls when device has no stat"

gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "0123456789"
photo=/sdcard/DCIM/Camera/IMG_20260731_013601.jpg
today="$(date +%Y-%m-%d)"
assert_eq "10"      "$(gp_remote_stat "$photo" 2>/dev/null | cut -f1)" "ls -l yields the size"
assert_eq "$today"  "$(gp_remote_stat "$photo" 2>/dev/null | cut -f2)" "ls -l yields the mtime date"

# --- stat mode: a device that does have stat should use it ---
rm -f "$s/no_stat"
gp_probe_stat_mode
assert_eq "stat" "$GP_STAT_MODE" "uses stat when available"
assert_eq "10"     "$(gp_remote_stat "$photo" 2>/dev/null | cut -f1)" "stat yields the size"
assert_eq "$today" "$(gp_remote_stat "$photo" 2>/dev/null | cut -f2)" "stat yields the mtime date"
touch "$s/no_stat"

# A missing camera dir must fail loudly rather than silently pulling nothing.
# This is the regression test for exit-status probing: adb shell does not
# propagate exit codes, so a probe written as `if adb shell ls "$c"` accepts
# every candidate and returns the first one unconditionally. The stub emulates
# that non-propagation, so this assertion fails against such a probe.
rm -rf "$s/fs/sdcard/DCIM"
gp_probe_camera_dir >/dev/null 2>&1; assert_nonzero $? "rc 1 when no camera dir exists"
assert_eq "" "$(gp_probe_camera_dir 2>/dev/null)" "prints nothing when no camera dir exists"

gp_test_summary
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_probe_camera_dir: command not found`

- [ ] **Step 3: Write minimal implementation**

Add to `glass-pull`, above `gp_main`:

```bash
GP_STAT_MODE="ls"

# Nothing about an unofficial AOSP 5.1.1 userland is guaranteed, so the camera
# directory, the hash tool, and even the presence of stat are all discovered.
# Measured on this device 2026-07-31: only /system/bin/md5 exists, and stat does
# not. The other branches are for portability, not decoration.

gp_probe_camera_dir() {
    local candidate out
    # Camera first: 100ANDRO also exists on this device but is empty.
    for candidate in /sdcard/DCIM/Camera /sdcard/DCIM/100ANDRO /storage/emulated/0/DCIM/Camera; do
        # Decide by OUTPUT, not exit status: adb shell does not propagate exit
        # codes here, so `if adb shell ls ...` would accept every candidate and
        # always return the first. `ls -d` echoes the path back when it exists
        # and prints "No such file or directory" when it does not, so an exact
        # match against the candidate is an unambiguous test. Plain `ls` cannot
        # be used: an existing-but-empty directory and a missing one both
        # produce no stdout.
        out="$(adb shell ls -d "$candidate" 2>&1 | tr -d '\r' | head -1)"
        if [[ "$out" == "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    gp_die "could not find a camera directory on the device (tried /sdcard/DCIM/Camera and friends)."
    return 1
}

# Probes by RUNNING each candidate against a file known to exist, not by asking
# `command -v`. Existence is the wrong question for wrapped tools: `command -v
# busybox` succeeds whenever busybox is installed and says nothing about whether
# it carries the sha1sum applet, so an existence probe would select
# "busybox sha1sum" on a busybox that only has md5sum. Requiring the invocation
# to actually emit a hash makes the probe agree with the later invocation by
# construction. A hash is 32 hex chars (md5) or 40 (sha1).
gp_probe_hash_tool() {
    local tool out
    for tool in sha1sum md5sum md5 "busybox sha1sum" "busybox md5sum" "toybox sha1sum" "toybox md5sum"; do
        # shellcheck disable=SC2086  # $tool may be two words
        out="$(adb shell $tool /system/build.prop 2>/dev/null | tr -d '\r' | awk '{print $1}')"
        if [[ "$out" =~ ^[0-9a-fA-F]{32,}$ ]]; then
            printf '%s\n' "$tool"
            return 0
        fi
    done
    return 1
}

gp_local_hash_cmd() {
    case "${1##* }" in
        md5sum|md5) printf 'md5sum\n' ;;
        *)          printf 'sha1sum\n' ;;
    esac
}

# adb shell does not reliably propagate exit codes on this platform, so decide
# by whether the output looks like a number rather than by return status.
gp_probe_stat_mode() {
    local out
    out="$(adb shell stat -c %s /system/build.prop 2>/dev/null | tr -d '\r' | tr -dc '0-9')"
    if [[ -n "$out" ]]; then
        GP_STAT_MODE=stat
    else
        GP_STAT_MODE=ls
    fi
}

# Prints "<size>\t<YYYY-MM-DD>". One call yields both because Android's ls -l
# already carries both, and on this device it is the only source.
gp_remote_stat() {
    local remote="$1" size="" date="" line epoch

    if [[ "$GP_STAT_MODE" == stat ]]; then
        line="$(adb shell stat -c '%s %Y' "$remote" 2>/dev/null | tr -d '\r')"
        size="$(awk '{print $1}' <<< "$line")"
        epoch="$(awk '{print $2}' <<< "$line")"
        if [[ "$epoch" =~ ^[0-9]+$ ]]; then
            date="$(date -d "@$epoch" +%Y-%m-%d 2>/dev/null || true)"
        fi
    else
        # -rw-rw-r-- root sdcard_rw  645953 2026-07-31 01:36 IMG_20260731_013601.jpg
        #  1          2    3         4      5          6     7
        # No link-count column, unlike GNU ls.
        line="$(adb shell ls -l "$remote" 2>/dev/null | tr -d '\r' \
                | grep -v '^total' | grep -v 'No such file' | head -1)"
        size="$(awk '{print $4}' <<< "$line")"
        date="$(awk '{print $5}' <<< "$line")"
    fi

    [[ "$size" =~ ^[0-9]+$ ]] || return 1
    [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || date=""
    printf '%s\t%s\n' "$size" "$date"
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_probe.sh` reports `0 failed`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_probe.sh
git commit -m "Add device probing for camera dir, hash tool, size, and mtime"
```

---

### Task 6: Verification

**Files:**
- Modify: `glass-pull` (add three functions and two globals above `gp_main`)
- Create: `tests/test_verify.sh`

**Interfaces:**
- Consumes: `gp_probe_hash_tool`, `gp_local_hash_cmd` (Task 5)
- Produces:
  - Globals `GP_HASH_TOOL` (device command, possibly empty) and `GP_LOCAL_HASH` (local command, always set)
  - `gp_hash_setup` → populates both globals; returns 0
  - `gp_local_hash PATH` → prints the local file's hash
  - `gp_remote_hash REMOTE_PATH` → prints the remote file's hash using the device tool, falling back to `adb exec-out cat | $GP_LOCAL_HASH`; returns 1 if neither works

On this device the fallback stays cold, since `md5` exists. It is implemented anyway because it is what keeps the deletion gate cryptographic if a future ROM drops `md5` — without it, the only remaining option would be a size comparison, which must never authorize a delete.

- [ ] **Step 1: Write the failing test**

Create `tests/test_verify.sh`:

```bash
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

# An empty read must not pass as a valid hash — FALLBACK path.
gp_scenario_add_photo "$s" "empty.jpg" ""
rm -f "$s/no_execout"
gp_remote_hash /sdcard/DCIM/Camera/empty.jpg >/dev/null 2>&1
assert_nonzero $? "hash of an empty read is rejected (fallback path)"

# ...and on the DEVICE-TOOL path, which is the only branch that runs on real
# hardware. A guard present only in the fallback protects nothing in production.
printf 'md5\n' > "$s/hashtool"
gp_hash_setup
assert_eq "md5" "$GP_HASH_TOOL" "device tool selected for the device-path check"
gp_remote_hash /sdcard/DCIM/Camera/empty.jpg >/dev/null 2>&1
assert_nonzero $? "hash of an empty read is rejected (device-tool path)"
assert_eq "" "$(gp_remote_hash /sdcard/DCIM/Camera/empty.jpg 2>/dev/null)" "device-tool path prints nothing for an empty read"

# Garbage from the device must not be accepted as a hash. Glass's legacy adb
# shell protocol multiplexes device stderr onto local stdout, so a local
# 2>/dev/null does NOT suppress device-side error text — it arrives where the
# hash was expected. Without a shape check it would be returned as a hash.
# NOTE both markers. `hash_garbage` blinds only the device-tool branch, so with
# exec-out still open gp_remote_hash correctly rejects the garbage and then
# legitimately RECOVERS through the fallback, returning a valid hash with rc 0.
# That recovery is desirable behaviour, not a failure — so to test the shape
# check in isolation the fallback must also be closed. Asserting rc 1 with
# exec-out available would be asserting against correct behaviour.
touch "$s/hash_garbage"
touch "$s/no_execout"
gp_remote_hash "$remote" >/dev/null 2>&1
assert_nonzero $? "device error text is rejected, not returned as a hash"
assert_eq "" "$(gp_remote_hash "$remote" 2>/dev/null)" "prints nothing when the device returns garbage"

# With the fallback open again, the same garbage must be rejected AND recovered.
rm -f "$s/no_execout"
assert_eq "$want" "$(gp_remote_hash "$remote" 2>/dev/null)" "garbage on the device path recovers via exec-out"
rm -f "$s/hash_garbage"

# The device tool must actually be PREFERRED. Without this, deleting the device
# branch entirely would go unnoticed and every photo would pay a second full USB
# read through exec-out. The stub logs every invocation.
: > "$s/log"
gp_remote_hash "$remote" >/dev/null 2>&1
assert_eq "0" "$(grep -c 'exec-out' "$s/log")" "device tool is preferred over exec-out"
assert_nonzero "$(grep -c 'shell md5' "$s/log")" "device tool was actually invoked"

# Differing content must produce differing hashes. Use an EQUAL-LENGTH tamper:
# a differing-length one would also pass a mere size comparison, which is
# exactly the degradation this whole gate exists to prevent.
printf 'md5\n' > "$s/hashtool"
gp_hash_setup
printf 'hellx glass' > "$local_copy"   # same 11 bytes as "hello glass"
assert_eq "11" "$(stat -c %s "$local_copy")" "tamper is the same length as the original"
if [[ "$(gp_local_hash "$local_copy")" != "$(gp_remote_hash "$remote")" ]]; then
    assert_ok 0 "equal-length tamper yields mismatched hashes"
else
    assert_ok 1 "equal-length tamper yields mismatched hashes"
fi

gp_test_summary
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_hash_setup: command not found`

- [ ] **Step 3: Write minimal implementation**

Add to `glass-pull`, above `gp_main`:

```bash
GP_HASH_TOOL=""
GP_LOCAL_HASH="sha1sum"

gp_hash_setup() {
    GP_HASH_TOOL="$(gp_probe_hash_tool 2>/dev/null || true)"
    GP_LOCAL_HASH="$(gp_local_hash_cmd "$GP_HASH_TOOL")"
    return 0
}

gp_local_hash() {
    "$GP_LOCAL_HASH" "$1" | awk '{print $1}'
}

# Prefers the device-side hasher (md5 on this device). Falls back to re-reading
# the file over exec-out and hashing it here — a second USB read, but it keeps
# verification cryptographic on a device with no hash utility. Never degrades to
# a size comparison.
# A candidate hash is acceptable only if it LOOKS like a hash and is not the
# hash of nothing.
#
# Two failure modes this closes, both of which otherwise return rc 0 with a
# plausible value:
#   - An empty byte stream hashes perfectly happily. A read that silently
#     returns zero bytes produces a valid-looking hash rather than an error, so
#     a photo that was never actually copied can "verify" and authorise its own
#     deletion.
#   - Glass's legacy adb shell protocol multiplexes device stderr onto local
#     stdout, so a local `2>/dev/null` does not suppress a device-side error
#     line. Without a shape check that error text is returned as a "hash".
#
# This MUST guard both branches of gp_remote_hash. On this device `md5` exists,
# so the device-tool branch is the only one that ever runs — a guard placed only
# in the exec-out fallback protects nothing in production.
# NOTE the case normalisation. The shape check deliberately accepts A-F, so a
# device tool emitting uppercase must not then slip past the empty comparison,
# which is against lowercase coreutils output. Without folding both sides,
# D41D8CD98F00B204E9800998ECF8427E passes as a valid hash — reinstating exactly
# the hole this function exists to close.
gp_hash_is_valid() {
    local h="${1,,}" empty="${2,,}"
    [[ "$h" =~ ^[0-9a-f]{32,}$ ]] || return 1
    [[ "$h" != "$empty" ]] || return 1
    return 0
}

# Consequence worth knowing: a genuinely zero-byte file on the device can never
# verify, so it is never deleted and warns on every run. That is the correct
# trade — refusing to delete something we cannot distinguish from a failed read.
gp_remote_hash() {
    local remote="$1" out empty_hash
    empty_hash="$(printf '' | "$GP_LOCAL_HASH" | awk '{print $1}')"

    if [[ -n "$GP_HASH_TOOL" ]]; then
        # shellcheck disable=SC2086  # GP_HASH_TOOL may be "busybox md5sum"
        out="$(adb shell $GP_HASH_TOOL "$remote" 2>/dev/null | tr -d '\r' | awk '{print $1}')"
        if gp_hash_is_valid "$out" "$empty_hash"; then
            printf '%s\n' "$out"
            return 0
        fi
    fi

    out="$(adb exec-out cat "$remote" 2>/dev/null | "$GP_LOCAL_HASH" 2>/dev/null | awk '{print $1}')"
    if gp_hash_is_valid "$out" "$empty_hash"; then
        printf '%s\n' "$out"
        return 0
    fi
    return 1
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_verify.sh` reports `0 failed`

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_verify.sh
git commit -m "Add hash verification with exec-out fallback"
```

---

### Task 7: The deletion gate and main loop

**Files:**
- Modify: `glass-pull` (add `gp_process_file` and `gp_run` above `gp_main`)
- Create: `tests/test_pull.sh`

**Interfaces:**
- Consumes: everything from Tasks 1–6
- Produces:
  - Globals `GP_DEST_ROOT`, `GP_STAGING`, `GP_CAMERA_DIR`, `GP_DELETE` (1/0), `GP_DRY_RUN` (1/0)
  - `gp_process_file NAME` → runs one file through every gate; returns 0 only when it was pulled, verified, filed, and (if `GP_DELETE=1`) the delete was attempted
  - `gp_run` → orchestrates preflight, probe, enumerate, and the per-file loop; returns 0 if no file failed

This is the task the whole design exists to protect. The tests below are the safety argument, not a formality.

- [ ] **Step 1: Write the failing test**

Create `tests/test_pull.sh`:

```bash
#!/usr/bin/env bash
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/scenario.sh"
GLASS_PULL_SOURCE_ONLY=1 source "$(dirname "$0")/../glass-pull"

gp_scenario_new >/dev/null
s="$GP_STUB_DIR"
GLASS_PULL_STATE="$s/state"; export GLASS_PULL_STATE
trap 'rm -rf "$s"' EXIT

GP_DEST_ROOT="$s/dest"
GP_DELETE=1
GP_DRY_RUN=0
cam=/sdcard/DCIM/Camera
today="$(date +%Y-%m-%d)"

gp_scenario_add_photo "$s" "IMG_20260731_013601.jpg" "good one"
gp_scenario_add_photo "$s" "IMG_20260731_013605.jpg" "another"
gp_scenario_add_photo "$s" "IMG_20260731_013715.jpg" "will fail to pull"
gp_scenario_add_photo "$s" "IMG_20260731_013720.jpg" "will corrupt"
gp_scenario_add_photo "$s" "IMG_nodate.jpg"          "no date in name"
gp_scenario_add_photo "$s" "notes.txt"               "not media"

printf 'IMG_20260731_013715.jpg\n' > "$s/fail_pull"
printf 'IMG_20260731_013720.jpg\n' > "$s/corrupt_pull"

gp_run >/dev/null 2>"$s/run1.err" || true

# --- each refusal must come from the gate it is meant to test ---
# Without these, a fixture whose corruption also changes the file's length is
# refused by the SIZE gate, the hash gate never runs, and mutating the hash gate
# away leaves the suite green. Asserting WHICH gate fired is what keeps each
# gate independently proven.
assert_eq "1" "$(grep -c 'pull failed.*IMG_20260731_013715' "$s/run1.err")" "failed pull is refused by gate 1"
assert_eq "1" "$(grep -c 'hash mismatch.*IMG_20260731_013720' "$s/run1.err")" "equal-length corruption is refused by gate 3"
assert_eq "0" "$(grep -c 'size mismatch' "$s/run1.err")" "no file in this run was refused by the size gate"

# --- clean files: filed by date and deleted ---
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013601.jpg" "clean file is filed by date"
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013605.jpg" "second clean file is filed"
gp_stub_deleted "$s" "IMG_20260731_013601.jpg"; assert_ok $? "verified file is deleted from device"

# --- mtime fallback: no date in the name, so the ls -l mtime files it ---
assert_exists "$GP_DEST_ROOT/${today%%-*}/$today/IMG_nodate.jpg" "undated name falls back to mtime"
assert_missing "$GP_DEST_ROOT/unfiled/IMG_nodate.jpg" "mtime fallback beats unfiled"

# --- failed pull: nothing local, nothing deleted ---
assert_missing "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013715.jpg" "failed pull leaves no local file"
gp_stub_deleted "$s" "IMG_20260731_013715.jpg"; assert_nonzero $? "failed pull does NOT delete from device"
assert_exists "$s/fs$cam/IMG_20260731_013715.jpg" "failed-pull file survives on device"

# --- hash mismatch: nothing filed, nothing deleted ---
gp_stub_deleted "$s" "IMG_20260731_013720.jpg"; assert_nonzero $? "hash mismatch does NOT delete from device"
assert_exists "$s/fs$cam/IMG_20260731_013720.jpg" "corrupted-pull file survives on device"
assert_eq "0" "$(find "$GP_DEST_ROOT" -name 'IMG_20260731_013720.jpg' | wc -l)" "corrupt file is never filed"

# --- non-media ignored entirely ---
gp_stub_deleted "$s" "notes.txt"; assert_nonzero $? "non-media is not deleted"
assert_missing "$GP_DEST_ROOT/unfiled/notes.txt" "non-media is not pulled"

# --- the successful deletion actually removed the device file ---
# gp_stub_deleted only proves `rm` was LOGGED. Assert the file is really gone,
# or the positive case is weaker than every negative case beside it.
assert_missing "$s/fs$cam/IMG_20260731_013601.jpg" "deleted file is really gone from the device"

# --- only the verified files were filed; nothing partial landed ---
# (The old '*.part' assertion here was vacuous: nothing in the implementation
# ever creates a .part file, so it could not fail against any behaviour.)
assert_eq "3" "$(find "$GP_DEST_ROOT" -type f | wc -l)" "exactly the three verified files were filed"

# --- index reflects only successes ---
gp_index_has "IMG_20260731_013601.jpg"; assert_ok      $? "success is indexed"
gp_index_has "IMG_20260731_013715.jpg"; assert_nonzero $? "failed pull is not indexed"
gp_index_has "IMG_20260731_013720.jpg"; assert_nonzero $? "hash mismatch is not indexed"

# --- rerun: retries the failures, does not re-pull successes ---
rm -f "$s/fail_pull" "$s/corrupt_pull"
: > "$s/log"
gp_run >/dev/null 2>&1 || true
assert_exists "$GP_DEST_ROOT/2026/2026-07-31/IMG_20260731_013715.jpg" "rerun recovers the previously failed pull"
assert_eq "0" "$(grep -c 'pull .*IMG_20260731_013601.jpg' "$s/log")" "rerun does not re-pull an indexed file"

# --- failed move into destination: must not delete ---
# This is the ONLY test proving gate 4 blocks a deletion. It cannot work as
# root, which ignores directory permissions — so rather than skipping silently
# (which would let the suite print "0 failed" with gate 4 unproven), fail loudly.
if [[ "$(id -u)" -eq 0 ]]; then
    assert_ok 1 "gate 4 is unprovable as root — re-run the suite as a normal user"
fi
if [[ "$(id -u)" -ne 0 ]]; then
    gp_scenario_new >/dev/null
    s2="$GP_STUB_DIR"
    GLASS_PULL_STATE="$s2/state"
    GP_DEST_ROOT="$s2/dest"
    gp_scenario_add_photo "$s2" "IMG_20260801_101010.jpg" "unmovable"
    mkdir -p "$GP_DEST_ROOT/2026/2026-08-01"
    chmod 500 "$GP_DEST_ROOT/2026/2026-08-01"
    gp_run >/dev/null 2>&1 || true
    gp_stub_deleted "$s2" "IMG_20260801_101010.jpg"; assert_nonzero $? "failed move does NOT delete from device"
    assert_exists "$s2/fs$cam/IMG_20260801_101010.jpg" "unmovable file survives on device"
    gp_index_has "IMG_20260801_101010.jpg"; assert_nonzero $? "failed move is not indexed"
    chmod 700 "$GP_DEST_ROOT/2026/2026-08-01"
    rm -rf "$s2"
fi

# --- truncated pull: the SIZE gate must catch it ---
# This is the fixture that gives the size-mismatch branch coverage. Without it
# nothing reaches that branch, and mutating it away leaves the suite green --
# even though its comment calls it the defence against a link drop truncating
# both the pull and the exec-out read at the same boundary.
gp_scenario_new >/dev/null
s5="$GP_STUB_DIR"
GLASS_PULL_STATE="$s5/state"
GP_DEST_ROOT="$s5/dest"
GP_DELETE=1
gp_scenario_add_photo "$s5" "IMG_20260803_090000.jpg" "twelve bytes here"
printf 'IMG_20260803_090000.jpg\n' > "$s5/truncate_pull"
gp_run >/dev/null 2>"$s5/err" || true
assert_eq "1" "$(grep -c 'size mismatch.*IMG_20260803_090000' "$s5/err")" "truncated pull is refused by gate 2"
gp_stub_deleted "$s5" "IMG_20260803_090000.jpg"; assert_nonzero $? "truncated pull is NOT deleted"
assert_exists "$s5/fs$cam/IMG_20260803_090000.jpg" "truncated-pull file survives on device"
assert_eq "0" "$(find "$GP_DEST_ROOT" -type f 2>/dev/null | wc -l)" "truncated file is never filed"
rm -rf "$s5"

# --- no remote size available: pulls and files, but refuses to delete ---
# The hash alone cannot tell a complete read from a truncation that hit both the
# pull and the exec-out channel at the same boundary. The size comparison is
# what closes that, so losing it must cost deletion, not silently pass.
gp_scenario_new >/dev/null
s4="$GP_STUB_DIR"
GLASS_PULL_STATE="$s4/state"
GP_DEST_ROOT="$s4/dest"
GP_DELETE=1
touch "$s4/no_size"
gp_scenario_add_photo "$s4" "IMG_20260802_121212.jpg" "sizeless"
gp_run >/dev/null 2>&1 || true
assert_exists "$GP_DEST_ROOT/2026/2026-08-02/IMG_20260802_121212.jpg" "file with no remote size is still pulled and filed"
gp_stub_deleted "$s4" "IMG_20260802_121212.jpg"; assert_nonzero $? "file with no remote size is NOT deleted"
assert_exists "$s4/fs$cam/IMG_20260802_121212.jpg" "unsized file survives on device"

# GP_SIZE_UNVERIFIED must be reset per file. It is a global mutated inside
# gp_process_file, so without the reset it would stay 1 for the rest of the
# process and silently suppress every later deletion. Restore the size source
# and confirm the NEXT file is deleted normally.
rm -f "$s4/no_size"
gp_scenario_add_photo "$s4" "IMG_20260802_131313.jpg" "sized again"
gp_run >/dev/null 2>&1 || true
gp_stub_deleted "$s4" "IMG_20260802_131313.jpg"; assert_ok $? "GP_SIZE_UNVERIFIED is reset per file, so the next file deletes"
assert_missing "$s4/fs$cam/IMG_20260802_131313.jpg" "the next file is really gone from the device"
rm -rf "$s4"

# --- no hash available anywhere: pulls but refuses to delete ---
gp_scenario_new >/dev/null
s3="$GP_STUB_DIR"
GLASS_PULL_STATE="$s3/state"
GP_DEST_ROOT="$s3/dest"
printf 'none\n' > "$s3/hashtool"
touch "$s3/no_execout"
gp_scenario_add_photo "$s3" "IMG_20260801_101010.jpg" "unverifiable"
gp_run >/dev/null 2>&1 || true
gp_stub_deleted "$s3" "IMG_20260801_101010.jpg"; assert_nonzero $? "unverifiable file is never deleted"
assert_exists "$s3/fs$cam/IMG_20260801_101010.jpg" "unverifiable file survives on device"
rm -rf "$s3"

gp_test_summary
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_run: command not found`

- [ ] **Step 3: Write minimal implementation**

Add to `glass-pull`, above `gp_main`:

```bash
GP_DEST_ROOT="$HOME/Pictures/Glass"
GP_CAMERA_DIR=""
GP_STAGING=""
GP_DELETE=1
GP_DRY_RUN=0
GP_SIZE_UNVERIFIED=0

# gp_run must call gp_hash_setup and must NEVER assign GP_HASH_TOOL directly.
# The empty-hash guard is only correct because gp_hash_setup sets GP_HASH_TOOL
# and GP_LOCAL_HASH together; setting one alone would compare an md5 against a
# sha1-of-nothing, which passes, resurrecting the hole gp_hash_is_valid closes.
#
# Note also what rc 0 from gp_remote_hash does and does not mean: it certifies
# the hash is well-formed and not the hash of nothing. It does NOT by itself
# certify that the bytes hashed are the whole file. Gate 2 carries that.

# Runs one file through every gate. Returns 0 only if it came down intact and
# landed in its final home. The device copy is removed at the very end and only
# on that basis — no earlier step may authorize a deletion, and nothing carries
# over from a previous run.
gp_process_file() {
    local name="$1"
    local remote="$GP_CAMERA_DIR/$name"
    local staged="$GP_STAGING/$name"
    GP_SIZE_UNVERIFIED=0

    # Read size and mtime before anything else: the mtime is the date fallback,
    # and it is unavailable once the file is gone.
    local rstat rsize rdate
    rstat="$(gp_remote_stat "$remote" 2>/dev/null || true)"
    rsize="$(cut -f1 <<< "$rstat")"
    rdate="$(cut -f2 <<< "$rstat")"

    # Gate 1: pull
    if ! adb pull "$remote" "$staged" >/dev/null 2>&1; then
        gp_warn "pull failed, leaving on device: $name"
        rm -f "$staged"
        return 1
    fi

    # Gate 2: size. This is NOT merely a cheap early-out — it is what closes the
    # truncation hole. `adb exec-out cat "$remote" | hash` discards every exit
    # status, so a link drop mid-transfer hashes the prefix that arrived and
    # yields a well-shaped, non-empty hash with rc 0. If the pull truncated at
    # the same boundary, the two hashes agree and a partial photo would verify.
    # Comparing the LOCAL size against the size the device reports is what
    # detects that, so a run with no usable size source may pull but must never
    # delete.
    local lsize
    lsize="$(stat -c %s "$staged" 2>/dev/null || printf '0\n')"
    if [[ -z "$rsize" ]]; then
        gp_warn "no remote size available; pulling but refusing to delete: $name"
        GP_SIZE_UNVERIFIED=1
    elif [[ "$rsize" != "$lsize" ]]; then
        gp_warn "size mismatch ($rsize vs $lsize), leaving on device: $name"
        rm -f "$staged"
        return 1
    fi

    # Gate 3: hash
    local rhash lhash
    if ! rhash="$(gp_remote_hash "$remote")"; then
        gp_warn "cannot verify (no usable hash path), leaving on device: $name"
        rm -f "$staged"
        return 1
    fi
    lhash="$(gp_local_hash "$staged")"
    if [[ "$rhash" != "$lhash" ]]; then
        gp_warn "hash mismatch, leaving on device: $name"
        rm -f "$staged"
        return 1
    fi

    # Gate 4: file it. Date from the filename, then the device mtime, then
    # unfiled/ — never a guess.
    local date dest
    date="$(gp_date_from_name "$name" || true)"
    [[ -n "$date" ]] || date="$rdate"
    dest="$(gp_dest_path "$GP_DEST_ROOT" "$date" "$name")"
    mkdir -p "$(dirname "$dest")" 2>/dev/null || true
    dest="$(gp_unique_path "$dest")"
    if ! mv "$staged" "$dest" 2>/dev/null; then
        gp_warn "could not move into place, leaving on device: $name"
        rm -f "$staged"
        return 1
    fi

    gp_index_add "$name" "$lsize" "$lhash" "$dest"

    # All four gates passed. Only now may the device copy go — and not even then
    # if the size could not be corroborated, since the hash alone cannot
    # distinguish a complete read from a truncation that hit both channels.
    if [[ "$GP_DELETE" -eq 1 && "$GP_SIZE_UNVERIFIED" -eq 0 ]]; then
        adb shell rm "$remote" >/dev/null 2>&1
        # adb shell does not propagate exit codes, so `|| gp_warn` would never
        # fire. Confirm the deletion by looking for the file instead.
        if gp_remote_stat "$remote" >/dev/null 2>&1; then
            gp_warn "verified and filed, but could not delete from device: $name"
        fi
    fi
    gp_info "$name -> $dest"
    return 0
}

gp_run() {
    gp_preflight || return 1
    GP_CAMERA_DIR="$(gp_probe_camera_dir)" || return 1
    gp_probe_stat_mode
    gp_hash_setup

    if [[ -z "$GP_HASH_TOOL" ]]; then
        gp_warn "device has no hash utility; falling back to reading each file twice over USB."
    fi

    GP_STAGING="$(mktemp -d)"
    # shellcheck disable=SC2064  # expand GP_STAGING now, not at trap time
    trap "rm -rf '$GP_STAGING'" EXIT INT TERM

    local names name failed=0 pulled=0 skipped=0
    names="$(adb shell ls "$GP_CAMERA_DIR" 2>/dev/null | tr -d '\r')"

    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        gp_is_media "$name" || continue
        if gp_index_has "$name"; then
            skipped=$((skipped + 1))
            continue
        fi
        if [[ "$GP_DRY_RUN" -eq 1 ]]; then
            local verb="pull"
            [[ "$GP_DELETE" -eq 1 ]] && verb="pull and delete"
            gp_info "would $verb: $name"
            continue
        fi
        if gp_process_file "$name"; then
            pulled=$((pulled + 1))
        else
            failed=$((failed + 1))
        fi
    done <<< "$names"

    gp_info "$pulled pulled, $skipped already had, $failed failed"

    # Clean up explicitly as well as via the trap. The trap is the safety net for
    # an interrupted run; this keeps staging dirs from piling up when gp_run is
    # called repeatedly in one shell, as the tests do.
    rm -rf "$GP_STAGING"
    GP_STAGING=""

    [[ "$failed" -eq 0 ]]
}
```

Note for the implementer: `trap ... EXIT` inside `gp_run` replaces any EXIT trap the
caller set. That is fine for the real CLI, where `gp_run` is the whole program, and the
explicit cleanup above keeps the test suite from leaking staging directories. Do not
`trap - EXIT` at the end — that would disarm cleanup for a subsequent interrupted run.

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_pull.sh` reports `0 failed`, and `ALL PASS` overall

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_pull.sh
git commit -m "Add per-file deletion gate and main pull loop"
```

---

### Task 8: CLI, dry run, and install

**Files:**
- Modify: `glass-pull` (fill in `gp_main`, add `gp_usage` and `gp_parse_args`)
- Create: `tests/test_cli.sh`
- Create: `README.md`

**Interfaces:**
- Consumes: `gp_run` (Task 7), `gp_die` (Task 4)
- Produces: `gp_usage` → prints usage to stdout; `gp_parse_args "$@"` → sets `GP_DRY_RUN`, `GP_DELETE`, `GP_DEST_ROOT`, returns 1 on an unknown flag and 2 for `--help`; `gp_main "$@"` → parse then run

- [ ] **Step 1: Write the failing test**

Create `tests/test_cli.sh`:

```bash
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

gp_test_summary
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run.sh`
Expected: FAIL — `gp_parse_args: command not found`

- [ ] **Step 3: Write minimal implementation**

Add `gp_usage` and `gp_parse_args` above `gp_main`, and replace `gp_main`:

```bash
gp_usage() {
    cat <<'EOF'
Usage: glass-pull [options]

Copies photos and video off a Google Glass over adb, files them by date under
~/Pictures/Glass, and deletes each device copy once the local copy is verified.

Options:
  --dry-run      Report what would be pulled and deleted; change nothing.
  --no-delete    Pull and file, but leave the device untouched.
  --dest DIR     Destination root (default: ~/Pictures/Glass).
  -h, --help     Show this message.
EOF
}

gp_parse_args() {
    GP_DRY_RUN=0
    GP_DELETE=1
    GP_DEST_ROOT="${GP_DEST_ROOT:-$HOME/Pictures/Glass}"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)   GP_DRY_RUN=1; shift ;;
            --no-delete) GP_DELETE=0; shift ;;
            --dest)
                # Reject a following token that is itself a flag. Without this,
                # `--dest --dry-run` silently sets the destination to the
                # literal string "--dry-run" and scatters photos into a
                # directory of that name.
                [[ $# -ge 2 && "$2" != -* ]] || { gp_die "--dest requires a directory"; return 1; }
                GP_DEST_ROOT="$2"; shift 2 ;;
            -h|--help)   gp_usage; return 2 ;;
            *)           gp_die "unknown option: $1"; gp_usage >&2; return 1 ;;
        esac
    done
    return 0
}

gp_main() {
    set -euo pipefail
    local rc=0
    gp_parse_args "$@" || rc=$?
    [[ "$rc" -eq 2 ]] && return 0
    [[ "$rc" -eq 0 ]] || return "$rc"
    gp_run
}
```

Create `README.md`. This is the project's front door — write it in full, do not
abbreviate:

````markdown
# glass-pull

Copies photos and video off a Google Glass onto a Linux box over adb, files them
by date, and removes each device copy once the local copy is proven identical.

Built for a Glass running the community AOSP 5.1.1 build, where Google Photos
backup is unavailable (no GApps) and MTP is too unreliable to trust.

## Why adb and not MTP

Glass's MTP stack does not enumerate `DCIM` dependably, and gvfs adds a layer that
fails in ways that are hard to diagnose. adb is already the working interface to
this device, so that is what this uses.

## Install

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/glass-pull" ~/.local/bin/glass-pull
```

Requires `adb` on `PATH`, and **bash 4 or newer** — the script uses `${var,,}`
case-folding, which bash 3.2 cannot parse. macOS ships bash 3.2 as `/bin/bash`;
install a current bash via Homebrew if `bash --version` reports 3.x.

Confirm the device is visible and authorized:

```bash
adb devices          # want exactly one line in state `device`
```

## Use

```bash
glass-pull --dry-run     # list what would be pulled and deleted; change nothing
glass-pull               # pull, file, then delete the verified device copies
glass-pull --no-delete   # pull and file only, leave the device untouched
glass-pull --dest DIR    # write somewhere other than ~/Pictures/Glass
```

Start with `--dry-run`. It is the only mode that touches nothing on either side.

### Where files land

```
~/Pictures/Glass/2026/2026-07-31/IMG_20260731_013601.jpg
~/Pictures/Glass/unfiled/SOMEFILE.jpg      # date could not be determined
```

The date comes from the filename (`IMG_YYYYMMDD_HHMMSS.jpg`), falling back to the
file's mtime on the device. If neither is usable the file goes to `unfiled/`
rather than being filed under a guess. Existing files are never overwritten — a
collision gets a `-1`, `-2` suffix before the extension.

## How deletion is made safe

Deleting from the device is the one irreversible thing this tool does, so it is
gated. A device file is removed only when **all four** of these held **during the
current run**:

1. `adb pull` exited zero
2. the local size matched the size reported by the device
3. the local hash matched the device's hash
4. the file moved successfully into its final path under the destination

Fail any gate and the device copy stays put, the file is left out of the index,
and the next run retries it. Nothing recorded in a previous run can authorize a
deletion.

**One case behaves differently, and it is worth knowing.** If the device cannot
report a file's size at all — as opposed to reporting one that disagrees — the
file is still pulled, hash-verified, and filed. It is safely on your disk. But it
is *not* deleted, because the size comparison is the only thing that rules out a
truncation which hit both the pull and the verification read at the same
boundary. Since the local copy is good, the file **is** recorded in the index, so
later runs skip it rather than fetching a second copy and filing it alongside the
first as `-1`.

The practical consequence: such a file warns once, then sits on the device
quietly. To see what is still there:

```bash
adb shell ls /sdcard/DCIM/Camera
```

and to make the tool re-examine everything from scratch, reset the index as
described under [Repeat runs](#repeat-runs).

Two consequences worth knowing:

- **Interrupting is safe.** Pull the USB cable mid-run, hit Ctrl-C — no data is
  lost and there is nothing to clean up. Just run it again.
- **Verification never weakens.** If the device turns out to have no hash utility,
  the script re-reads each file over `adb exec-out` and hashes it locally rather
  than falling back to comparing sizes. If even that is unavailable it pulls
  normally but refuses to delete anything, and says so.

## Repeat runs

A run records each successfully filed file in `~/.local/state/glass-pull/pulled.tsv`
(name, size, hash, local path, timestamp). Files already listed there are skipped,
so running it repeatedly is cheap and safe.

To make the tool forget everything and re-pull from scratch:

```bash
rm -rf ~/.local/state/glass-pull
```

Set `GLASS_PULL_STATE` to relocate that file.

## Notes on this particular device

Probed 2026-07-31 rather than assumed — an unofficial ROM guarantees nothing:

| | |
|---|---|
| Camera directory | `/sdcard/DCIM/Camera` (`/sdcard/DCIM/100ANDRO` also exists, empty) |
| Filenames | `IMG_20260731_013601.jpg` |
| Hash tools | only `/system/bin/md5` — no `sha1sum`, `md5sum`, `busybox`, `toybox` |
| `stat` | absent, so size and mtime are parsed out of `ls -l` |

Android's `ls -l` has no link-count column, unlike GNU `ls`, so field 4 is the size
and field 5 is the date. The test stub reproduces that shape exactly; if it drifts
to GNU format the parsing tests would pass against a lie.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `no device attached` | Cable is charge-only, or Glass is asleep. Some USB cables carry no data lines. |
| `device is unauthorized` | Accept the USB debugging prompt on the Glass display. |
| `more than one device attached` | Another Android device is plugged in. Unplug it — the script refuses to guess. |
| Everything lands in `unfiled/` | Filenames do not match the expected pattern and mtimes are unreadable. Check `adb shell ls -l /sdcard/DCIM/Camera`. |
| `verified and filed, but could not delete` | The local copy is safe; only the device-side removal failed. Usually a permissions issue on `/sdcard`. |

## Tests

```bash
bash tests/run.sh
```

The suite runs against a stub `adb` and needs no device attached. The stub
reproduces this device's quirks deliberately: `md5` as the only hash tool, no
`stat`, and Android's `ls -l` column layout.

Most of the suite exists to pin down the deletion gate — that a hash mismatch, a
failed pull, and a failed move each leave the device file **intact**.

> **If you add tests:** call `gp_scenario_new` as a plain statement, never as
> `s="$(gp_scenario_new)"`. Command substitution runs it in a subshell, which
> discards the `PATH` change that installs the stub — pointing the tests at your
> real Glass, where they would delete real photos. `gp_scenario_new` hard-exits if
> `adb` does not resolve into the stub directory; leave that guard alone.

## Scope

Does not transcode, rewrite EXIF, generate thumbnails, run on a schedule, or upload
anywhere. It moves files off the device and files them by date.
````

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/run.sh`
Expected: PASS — `test_cli.sh` reports `0 failed`, and `ALL PASS` overall

- [ ] **Step 5: Commit**

```bash
git add glass-pull tests/test_cli.sh README.md
git commit -m "Add CLI flags, dry run, and README"
```

---

## Final verification against real hardware

Glass is attached and authorized as of 2026-07-31 (`0123456789ABCDEF`, 9 photos in
`/sdcard/DCIM/Camera`). After Task 8:

- [ ] `bash tests/run.sh` reports `ALL PASS`
- [ ] `adb devices` shows exactly one device in state `device`
- [ ] `./glass-pull --dry-run` lists all 9 real filenames and modifies nothing — confirm with `adb shell ls /sdcard/DCIM/Camera` before and after
- [ ] `./glass-pull --no-delete` pulls all 9; confirm they open, land under `~/Pictures/Glass/2026/2026-07-30/` and `2026-07-31/`, and that the device still has every one
- [ ] Confirm the probe selected `md5` and `GP_STAT_MODE=ls`, matching what was measured by hand
- [ ] Reset state (`rm -rf ~/.local/state/glass-pull ~/Pictures/Glass`), then run `./glass-pull` for real; confirm the device camera dir is empty afterwards and all 9 files open locally
- [ ] Spot-check one file end to end: `md5sum` of the local copy equals the `adb shell md5` value captured before the run
