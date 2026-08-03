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
