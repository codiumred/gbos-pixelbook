# Roadmap and open decisions

Kept so nothing the owner asked for gets lost between sessions. Last updated 2026-11-26 (late). "Owner" = the person whose laptops
these are; items marked **DECIDE** need an answer before work starts.

## Done and verified on hardware (the Acer, owner's reports)
- From a USB stick (2026-11-26): boots to the desktop; sound, touchpad, top-row keys, Wi-Fi 5 GHz and Bluetooth work; the
  "finish setup later" flow skips the dead-end update page (`GB_SETUP_DEFERRED`, default on); adb over Wireless debugging.
- Internal install, classic (erases ChromeOS), then boot from the internal disk with no stick (2026-11-27 and after). The boot
  menu of an internal install shows only "Googlebook OS" (safe mode, debug options and firmware settings stay on the stick's menu).
- Lid close sleeps (`s2idle`, set in the normal boot entry) and a screen-lock PIN locks on wake (without a PIN nothing locks, as
  expected for Android).
- Firmware: `crossystem dev_default_boot=altfw` makes the firmware's own menu offer the alternate bootloader first; edk2, then
  GRUB. (ChromeOS's "internal disk" entry cannot boot once ChromeOS is gone.)

## Tried and dropped
- **Install beside ChromeOS** (shrink STATE, append our partitions): built and tested in QEMU, but the Acer's STATE is an LVM2
  member (newer ChromeOS), not ext4, so `resize2fs` cannot shrink it; the installer refuses with that reason. Kept in the code
  and docs (`docs/omnigul.md`) for a ChromeOS whose STATE is ext4. Going back to ChromeOS is the recovery USB stick.

## Next, in order
1. **Maintenance system and update flow** (see "Update system" below). Open question for the owner: the install reserves
   8 GiB (`GBMAINT`), which cannot hold a second copy of the system (about 14 GiB) plus a maintenance Linux. Proposed: reserve
   about 20 GiB, stage a verified copy of the new system there, and have the maintenance system copy it over the live
   partitions (resumable after a power cut). The alternative is true A/B slots, which means renamed partitions. Decide before the
   laptop for the owner's father is installed. The boot menu gets "Update Googlebook OS" only when this exists.
2. **Android notifier APK** (see below). Do not forget.
3. The image for the owner's father is built without `GB_DEV_ADB`.
4. Repo reorganisation and porting (see below).

## Update system (all optional at install time, including the Android notifier app)
Design lessons are in `docs/updates.md`. Decided with the owner:
- **Sign the update feed**, and verify the signature on the device before trusting any URL or hash.
- **A check never downloads**; it only notifies. Installing is a separate, deliberate step.
- **A list of refusals before any write**: different partition table, an older Google build, a new Google kernel (needs a new
  toolkit release first), too little space, a checksum failure.
- **Never write user data, the partition table or the security stores**, and read every write back. (Exception for developers:
  a flag on the stick tools that allows wiping, so development is not slowed.)
- Two copies of the system and an atomic switch, instead of a step-by-step journal (see the owner's question: a journal only
  exists to recover from a power cut in the middle of an in-place update; if the new system is written into spare space and
  one small write switches to it, there is nothing half-done to recover).
- Trial boot with a "booted fine" marker and automatic fallback; no rollback after the commit.
- **Android notifier APK**: reads the signed feed, notifies "update available", never downloads on a check. **Do not forget it.**
  It waits until the feed and the update entry it points at exist. Needs: Android SDK platform jar (download from Google), a
  signing key, and `docs/updates.md`'s feed format.
- The weekly GitHub check (`.github/workflows/check-recovery.yml`) can publish the "this build fits" verdict as the feed.

## Repo reorganisation (owner asked not to forget)
- `origin` is `codiumred/gbos-pixelbook`, the owner's own account. The `omnigul` work lives on its own branch there. **DECIDE** when
  to merge it into `main` as a second board (`BOARD=eve` and `BOARD=omnigul` share the build, installer and update system): not
  before the Pixelbook build has been retested with the shared changes (`patch_oem.sh`, the installer, GRUB).
- Rename the project neutrally (it is no longer Pixelbook-only) when it merges.
- Documentation: `omnigul-summary.md` was folded into `omnigul.md` (done); still to do: make `BUILD.md` and `INSTALL.md`
  board-neutral and remove dead instructions; `engineering-notes.md` stays as the log.
- Pixelbook, still unverified there: the deferred-setup flow (`patch_oem.sh` is shared, so the Pixelbook build includes it by
  default, but it has only been run on the Acer), the 30-second boot menu (ported to `build_eve_image.sh`), the internal-install
  menu trimming and sleep-in-the-normal-entry (Omnigul builder only so far).
- Delete leftovers: `GBVENDOR_OLD`/`userdata_old` handling once nothing needs it.

## Not doing
Cross Device Services workarounds; hiding the Phone Link button; faking build identity.
