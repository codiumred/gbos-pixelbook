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

## What two other projects teach (checked 2026-11-26; ideas only, no code taken)

Licences matter here: **gbos-x86 states no licence** (so its code cannot be reused) and **googlebook-anywhere is GPL-3.0-or-later**
(not compatible with this MIT repository). Everything below is a design lesson to implement ourselves.

- **Sign the update feed and check it on the device** (gbos-x86): the app verifies a signature on the feed against a public key
  already on the laptop before it trusts any URL or hash. Ours must do the same; hashes fetched over TLS alone are not enough
  for something that rewrites the operating system.
- **Never download on a check, only notify** (gbos-x86): checking is cheap and silent, installing is a deliberate step.
- **Journal, trial boots, commit** (gbos-x86): stage the new system, switch, count tries; the new system proves itself by
  writing a "boot ok" marker a minute after `sys.boot_completed`; three starts without the marker restore the old one; a
  power cut mid-switch is undone from a journal at the next start. After commit there is no rollback.
- **Two slots and a "(previous version)" menu entry** (googlebook-anywhere): the new system goes into the slot that is not the
  default, the running one is untouched, the menu is pointed at the new one; rolling back is swapping two menu entries.
- **A list of refusals before any write** (googlebook-anywhere): different partition table, older Google build, too little
  space, checksum failure, anything that changes how the lock screen or keystore keys are derived.
- **Never write user data, the partition table or the security stores; read every write back** (googlebook-anywhere).
- **Honest limit shared by both:** once a new Android has run, `/data` may have been upgraded and the previous system may not
  start with it. Rollback is reliable only up to the first successful boot of the new system, so the trial boot should be kept
  as short and as non-invasive as possible, and a failed trial must be able to fall back without touching `/data`.

## Space reserved at install time

`install/install_to_disk.sh` takes `MAINT_GIB=<n>` (the Omnigul builder passes 8, `GB_MAINT_GIB` changes it): the last n GiB of a
fresh install become an unused partition named `GBMAINT`, userdata ends before it, `--update` ignores it. It is where the
maintenance system would live. It is set aside at install time because shrinking an ext4 that holds someone's data later is the
risky operation.
