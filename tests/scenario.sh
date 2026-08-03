#!/usr/bin/env bash
# Builds a fake-device scenario and puts the stub adb on PATH.

# IMPORTANT: call this as a plain statement, never inside $( ). Command
# substitution always forks a subshell in bash, and this function's `export
# GP_STUB_DIR` / `export PATH` only take effect in that subshell — they never
# reach the caller. Written as `s="$(gp_scenario_new)"`, every `adb` call that
# follows resolves through the *caller's* unmodified PATH, which on a machine
# with the Android SDK installed and a device attached means talking to the
# real Glass instead of the stub. The guard at the end of this function exists
# to turn that mistake into a loud, immediate failure instead of a test suite
# that quietly reaches real hardware (and, from Task 7 onward, deletes real
# files off it).
#
# Correct idiom:
#     gp_scenario_new >/dev/null
#     s="$GP_STUB_DIR"
gp_scenario_new() {
    local dir stubdir resolved

    # Primary guard: detect being invoked inside a subshell (command
    # substitution, a pipeline stage, a background job, etc.) BEFORE doing
    # any work. This is the actual failure mode of `s="$(gp_scenario_new)"`:
    # $BASH_SUBSHELL is 0 at top level and >0 inside $( ), so this catches it
    # reliably. A resolved-adb check alone is not sufficient here — inside
    # the subshell, `command -v adb` already sees the just-modified PATH and
    # resolves "correctly", even though that PATH never escapes the subshell.
    # The bug only shows up a statement later, in the caller, which is why it
    # must be caught here instead.
    if [[ "$BASH_SUBSHELL" -gt 0 ]]; then
        printf 'FATAL: gp_scenario_new was called inside a subshell (e.g. $( )).\n' >&2
        printf 'Its export of GP_STUB_DIR/PATH would never reach the calling script,\n' >&2
        printf 'so tests could silently fall through to the real adb and real Glass.\n' >&2
        printf 'Call it as a plain statement: gp_scenario_new >/dev/null; s="$GP_STUB_DIR"\n' >&2
        # `exit` here only terminates this subshell (command substitution
        # forks one), which the calling script would not notice without
        # `set -e`. $$ still names the top-level script's PID even from
        # inside a subshell (unlike $BASHPID), so signal it directly to make
        # this a real hard stop instead of a silently-swallowed subshell exit.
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
gp_scenario_add_photo() {
    local dir="$1" name="$2" content="${3-photo-$2}"
    printf '%s' "$content" > "$dir/fs/sdcard/DCIM/Camera/$name"
}

# True if the stub was asked to remove this remote basename.
# No trailing `$` anchor: gp_shq wraps every device-side path in single
# quotes, so the logged argv now ends in a literal `'` after the name, not
# the name itself.
gp_stub_deleted() {
    local dir="$1" name="$2"
    grep -q "^shell rm .*/$name" "$dir/log"
}
