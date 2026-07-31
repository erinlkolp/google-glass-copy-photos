#!/usr/bin/env bash
# Builds a fake-device scenario and puts the stub adb on PATH.

gp_scenario_new() {
    local dir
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
    PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")/stub" && pwd):$PATH"
    export PATH

    printf '%s\n' "$dir"
}

# Adds a file to the fake device's camera directory.
gp_scenario_add_photo() {
    local dir="$1" name="$2" content="${3:-photo-$2}"
    printf '%s' "$content" > "$dir/fs/sdcard/DCIM/Camera/$name"
}

# True if the stub was asked to remove this remote basename.
gp_stub_deleted() {
    local dir="$1" name="$2"
    grep -q "^shell rm .*/$name\$" "$dir/log"
}
