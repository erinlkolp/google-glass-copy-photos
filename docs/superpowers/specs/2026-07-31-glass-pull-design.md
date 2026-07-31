# glass-pull — design

**Date:** 2026-07-31
**Status:** approved, not yet implemented

## Problem

Photos and video taken on Erin's Google Glass need to reach the Linux box. There is
no working sync path today: the device runs a community AOSP 5.1.1 build with no
GApps, so Google Photos auto-backup is unavailable, and Glass's MTP stack does not
enumerate `DCIM` reliably enough to depend on.

## Approach

A shell script driving `adb`. The device already has adb and root working from the
Glass Gesture Launcher project, so this reuses an interface known to be reliable on
this hardware rather than introducing MTP or gvfs.

Rejected alternatives:

- **MTP mount** — flaky on Glass, and adds a filesystem layer that fails in ways that
  are hard to diagnose.
- **Google Photos backup** — requires GApps, which this ROM does not have.
- **udev-triggered auto-pull** — considered and declined. Deletion is enabled, so runs
  should happen while the user is watching.

## Behavior

Manual invocation. Incremental: files already pulled are not pulled again. After a
file is verified locally it is deleted from the device.

Layout on disk:

```
~/Pictures/Glass/2026/2026-07-31/20260731_142233_001.jpg
~/Pictures/Glass/unfiled/<name>          # date could not be determined
```

Both stills and video are collected: `.jpg`, `.jpeg`, `.png`, `.mp4`, `.3gp`, matched
case-insensitively. Anything else in the camera directory is ignored and left on the
device.

## Pipeline

Each file moves through the full chain or it does not count:

```
preflight → probe → enumerate → skip-known → pull to staging
         → verify size → verify hash → file into destination → delete on device → index
```

The ordering is the safety property, and it is the core of this design.

### Deletion gate

A file is deleted from the device only when **all** of the following are true **within
the current run**:

1. `adb pull` exited zero
2. local size equals the size reported by the device
3. local hash equals the device-side hash
4. the file was successfully moved from staging into its final destination path

Failing any gate leaves the device copy intact and the file unindexed, so the next run
retries it. No state carries across runs to authorize a deletion.

This makes the script idempotent: interrupting it — unplugging the cable, Ctrl-C —
loses no data and requires no cleanup beyond rerunning.

### Preflight

Refuses to proceed unless exactly one device is attached and reports state `device`.
`unauthorized`, `offline`, zero devices, and multiple devices each produce a distinct
error message. No guessing which device is the Glass.

### Probe

Resolves two things that must not be assumed on an unofficial AOSP 5.1.1 build:

- **Camera directory.** `/sdcard/DCIM/Camera` is the expected location; the script
  confirms it exists and falls back to searching `/sdcard/DCIM` before giving up.
- **Hash tool.** Tries `sha1sum`, `md5sum`, `md5`, then `busybox`/`toybox` variants.
  Android 5.1.1's stock toolbox is thin here, so none of these is guaranteed.

### Verification

Preferred: device-side hash compared against a local hash of the same algorithm.

Fallback when the probe finds no usable device-side hash tool: re-read the remote file
with `adb exec-out cat` and hash that stream locally. This costs a second read over USB
but requires zero device-side tooling.

Verification never degrades to a size-only check. If neither hash path is available the
script drops to no-delete mode and reports that prominently — it will still pull, it
will not delete.

`adb exec-out` is used rather than `adb shell` for any data that must survive intact,
since `adb shell` mangles binary output with CRLF translation.

### Filing

Date resolution, in order:

1. Glass's `YYYYMMDD_HHMMSS_*` filename pattern
2. the device file's mtime
3. `unfiled/` — never a guessed date

A local name collision where the hash differs gets a numeric suffix. Existing files are
never overwritten.

### Index

`~/.local/state/glass-pull/pulled.tsv`, one row per successfully filed file:
filename, size, hash, final local path, pull timestamp.

With deletion enabled the device empties itself, so the index is not strictly required
for deduplication. It is kept because it covers the case where verification succeeded
but the device-side delete failed, it provides an audit trail of where each file came
from, and it keeps `--no-delete` runs incremental.

## Interface

```
glass-pull [--dry-run] [--no-delete] [--dest DIR]
```

- `--dry-run` — report what would be pulled and deleted; touch nothing on either side
- `--no-delete` — pull and file, but leave the device untouched
- `--dest DIR` — override `~/Pictures/Glass`

## Error handling

- `set -euo pipefail` throughout.
- Staging directory outside the destination tree, so a partial pull never appears in
  `~/Pictures`.
- Trap on `EXIT`/`INT` clears staging.
- Device disconnect mid-run surfaces as a failed pull, which is already handled by the
  deletion gate: nothing is deleted, nothing is indexed.

## Testing

A stub `adb` placed earlier on `PATH` replays canned device output, letting the delete
decision logic be tested without hardware. Required cases:

- hash mismatch leaves the device file intact
- failed `adb pull` leaves the device file intact
- failed move into destination leaves the device file intact
- absent device-side hash tool triggers the `exec-out` fallback
- absent hash tool *and* failed fallback forces no-delete mode
- a clean run deletes exactly the files that verified
- rerunning after a partial run pulls only what was missed

Direct unit tests for the pure functions: date-from-filename parsing (including the
mtime and `unfiled/` fallbacks), destination path construction, collision suffixing,
and index read/write.

## Out of scope

- Pulling anything other than camera media
- EXIF rewriting, transcoding, or thumbnailing
- Any automatic or scheduled invocation
- Pushing to a remote or cloud destination
