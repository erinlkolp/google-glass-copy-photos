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

Resolves what must not be assumed on an unofficial AOSP 5.1.1 build:

- **Camera directory.** Tries a fixed, ordered list of three candidates —
  `/sdcard/DCIM/Camera`, `/sdcard/DCIM/100ANDRO`, `/storage/emulated/0/DCIM/Camera`
  — confirming each with `ls -d` before falling through to the next. This is not a
  search of `/sdcard/DCIM`; a camera directory under any other name is not found.
- **Hash tool.** Tries `sha1sum`, `md5sum`, `md5`, then `busybox`/`toybox` variants.
- **Size and mtime.** Tries `stat -c`, falling back to parsing `ls -l`.

#### Measured on Erin's device, 2026-07-31

Probed directly rather than assumed. These drive several decisions below:

| Fact | Value |
|---|---|
| Device | `0123456789ABCDEF`, `model:Glass_1`, `product:aosp_glass_1` |
| Camera dir | `/sdcard/DCIM/Camera` (9 photos). `/sdcard/DCIM/100ANDRO` also exists but is empty |
| Filename convention | `IMG_20260731_013601.jpg` — **`IMG_` prefix, no trailing counter** |
| Hash tools | **only `/system/bin/md5`.** No `sha1sum`, no `md5sum`, no `busybox`, no `toybox` |
| `md5` output | `<hash>  <path>` — same shape as `md5sum` |
| `stat` | **absent.** `/system/bin/sh: stat: not found` |
| `ls -l` | `-rw-rw-r-- root sdcard_rw  645953 2026-07-31 01:36 IMG_20260731_013601.jpg` |
| `ls -d` | **not yet confirmed on hardware.** The camera-directory probe depends on it echoing the path back verbatim on a hit and printing "No such file or directory" on a miss, matching the test stub's assumed shape — this has not been independently verified against the real device the way `ls -l` and `md5` output were |
| Free space | 12.5G of 12.7G on `/sdcard` |

Three consequences:

1. **The filename pattern is `IMG_YYYYMMDD_HHMMSS`, not the bare `YYYYMMDD_HHMMSS_NNN`
   originally assumed here.** Date extraction therefore searches for an 8-digit date
   followed by a 6-digit time *anywhere* in the name rather than anchoring at the start,
   which handles both shapes.
2. **`stat` does not exist, so size and mtime both come from parsing `ls -l`** — one
   call yields both. Field 4 is the byte size, field 5 is an already-formatted
   `YYYY-MM-DD` mtime, field 7 is the name. This makes the mtime date fallback cheap.
3. **The device hash tool will be `md5`, paired with local `md5sum`.** The `exec-out`
   fallback therefore stays cold on this device — no double read in the normal case.
   It remains implemented, because it is what keeps the deletion gate honest if a future
   ROM drops `md5` too.

Space is not currently a pressure (12.5G free), so deletion here is about keeping the
camera roll tidy rather than about capacity.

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

1. an 8-digit date + 6-digit time embedded anywhere in the filename, as in
   `IMG_20260731_013601.jpg`, validated for plausible month and day
2. the device file's mtime, read from `ls -l`
3. `unfiled/` — never a guessed date

Any local name collision gets a numeric suffix, unconditionally — the destination path
is never hash-compared against the incoming file, only checked for existence. Existing
files are never overwritten.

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
