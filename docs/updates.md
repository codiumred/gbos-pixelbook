# Keeping an installed Omnigul up to date: options and limits

Written for the project owner, 2026-11-26. Nothing here is built except where it says so.

## What is hard, and what is not

An update is not "download a new Google image". Google's recovery image is the input; what runs is that image *after* this
repository's assembly (derived vendor partition with software KeyMint, board overlays, SELinux additions, GRUB, and our
kernel). So an updater has to repeat the assembly, and has to say no when the new image no longer fits.

| Piece | Where it can run | Notes |
|---|---|---|
| Download Google's recovery (7.3 GB) | anywhere with Wi-Fi | Straight from Google's own host; nothing to host ourselves. |
| Assembly (extract, tool VM, overlays, policy, GRUB) | a Linux with python, qemu, erofs-utils, e2fsprogs, mtools | Not inside Android: needs raw partition access and qemu. |
| Kernel | **not** on the laptop | Only changes when Google's kernel changes (the last three builds had the same one). The kernel is GPL: a prebuilt one can ship with a toolkit release. |
| Fit check | same Linux | `scripts/check_recovery.sh` already does it (same kernel? all modules present?). |
| Boot check | same Linux, with KVM | `qemu/qemu_gbrunch_boot.sh` boots the assembled image without a GPU and looks for `sys.boot_completed`. |
| Swap in, keep data | same Linux, before Android starts | The installer's update mode already keeps `/data` (verified in QEMU for the Pixelbook). |

Limits worth knowing:
- Never publish the assembled image (Google's software in it). A private server for one household is not publishing, but
  it is infrastructure to keep alive. Pulling from Google and assembling on the laptop needs no server.
- A new Google kernel cannot be handled by the laptop. The updater must refuse, and the toolkit needs a new release first.
- An Android app cannot do the work: no raw disk access, no qemu. It can check for updates and notify.
- Google's own updater does not work on these images, and Google's setup nags when it sees an old build; staying
  current matters for first-run setup too.

## Recommended shape

1. **Internal install first** (not built for Omnigul; the Pixelbook installer targets eMMC and needs NVMe handling).
   Two copies of the OS (slot A / slot B) fit easily on 256 GB.
2. **Second GRUB entry: "Update Googlebook OS".** Boots a small maintenance Linux from its own partition. It joins Wi-Fi
   (asks for the password once, remembers it in its own partition), downloads Google's recovery, fetches the latest toolkit
   release (public, GPL kernel included), runs the fit check, assembles into the *other* slot, runs the QEMU boot check, and
   only then points GRUB at the new slot. Any failed step stops before anything changes. This is the "no extra machines,
   no sticks" path; it takes a long time (download plus assembly, think an hour) but needs nobody at a keyboard after
   the first prompt.
3. **Rollback.** GRUB boots the new slot once on trial; an Android-side service writes a "booted fine" marker to the small
   log partition; if the marker is missing next boot, GRUB goes back to the old slot, which stays in the menu as
   "(previous version)".
4. **Android notifier app** (small APK): checks Google's catalog and the toolkit's release feed (both public), posts
   "Update available", and says: restart, pick "Update Googlebook OS". It does not need to touch the disk.

## Built so far

`scripts/check_recovery.sh` (fit check), `scripts/stage_update.sh` (check, build, boot check, stage; run on the build VM),
`scripts/update_usb_macos.py` (write only changed partitions to a stick). The maintenance entry, slots, rollback and notifier
are not started.
