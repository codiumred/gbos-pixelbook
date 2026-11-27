# Roadmap and open decisions

Kept so nothing the owner asked for gets lost between sessions. Last updated 2026-11-26 (late). "Owner" = the person whose laptops
these are; items marked **DECIDE** need an answer before work starts.

## Done and verified on hardware (the Acer, USB stick)
Boots to the desktop; sound, touchpad, top-row keys work (owner, 2026-11-26); Wi-Fi 5 GHz and Bluetooth connect; first-boot
"finish setup later" flow skips the dead-end update page (`GB_SETUP_DEFERRED`, default on); adb over Wireless debugging.

## Done in QEMU only (needs a real run)
- Internal install to an emulated NVMe disk (`qemu/qemu_installer_test.sh`, 21 min): partitions copied and checksummed,
  userdata formatted, 8 GiB `GBMAINT` reserved at the end.
- Boot of that installed disk with no stick (`qemu/qemu_internal_boot.sh`): UEFI -> GRUB from the disk's own ESP -> Android
  init, apexd, keystore2, zygote, surfaceflinger started, `/data` mounted from the disk, no panics.

## Next, in order
1. **SUPERSEDED 2026-11-27: the beside install does not work on the Acer, so ChromeOS is erased (classic install, recovery USB made).**
   VERIFIED on the Acer: "Check the internal disk first" reported `/dev/nvme0n1p1 contains a LVM2_member file system`: newer ChromeOS
   keeps its data in LVM inside STATE, which `resize2fs` cannot shrink (our QEMU stand-in wrongly used plain ext4). The installer now
   refuses with that reason. Shrinking LVM (encrypted thin volumes) was judged too risky. Text below is the old plan, kept for ext4 ChromeOS.
   Earlier text: **Decided 2026-11-26: install beside ChromeOS** (the owner wants a one-key way back for his father). Built: STATE is checked
   and shrunk (default 32 GiB, files kept), our partitions are appended at 13+, names and types that clash with ChromeOS's are
   left out, GRUB finds boot_a through `gb_bootpart` in `install.cfg`, the old table is saved (stick and `GB-ESP`), `--plan`
   writes nothing. Tested on a stand-in disk with the Acer's real table (`install/test_layout.sh`, `CHROMEOS=1
   qemu/qemu_installer_test.sh`). **Still to do on the laptop, in this order:** (a) the owner makes a ChromeOS recovery USB
   stick; (b) shut ChromeOS down normally, boot the stick, run "Check the internal disk first" and read the plan; (c) run the
   install; (d) see which entry the firmware's boot menu shows for `GB-ESP`, boot it, then set it as the default (`crossystem
   dev_default_boot=altfw` from ChromeOS's shell; see docs/RESTORE-CHROMEOS.md); (e) check that ChromeOS still starts.
   The wipe-everything entry stays in the menu for a clean start.
2. Suspend / lid close. Mode available: `s2idle` (and `shallow`); the image blocks sleep on purpose. Test with the boot menu's
   "Suspend test" entry; read the logs over adb after resume.
3. Maintenance system + update flow (see "Update system").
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
- **DECIDE: where the Omnigul work lives.** `origin` is `codiumred/gbos-pixelbook`, which is not the owner's fork. Options:
  (a) fork it under the owner's account and merge the `omnigul` branch into the fork's `main` as a second board (`BOARD=eve`
  and `BOARD=omnigul` share the build, installer and update system), then offer generally useful parts upstream as pull
  requests; (b) keep a long-lived branch (simple, but every upstream change needs merging); (c) a separate repository for the
  board with this one as a dependency (heavier). Recommendation: (a).
- Rename the project neutrally (it is no longer Pixelbook-only) when it moves.
- Consolidate documentation: `omnigul-summary.md` is a snapshot of the first weekend and duplicates `omnigul.md`; fold both
  into one board page, keep `engineering-notes.md` as the log, make `BUILD.md`/`INSTALL.md` board-neutral, remove dead
  instructions.
- Port from `omnigul` to `main`: the deferred-setup flow (it applies to the Pixelbook too), `update_usb_macos.py`,
  the vendored gbrunch files, `stage_update.sh`, the x86 sysroot installer build, the NVMe/`GBMAINT` installer changes.
- Delete leftovers: unused scripts in `windows/`, `GBVENDOR_OLD`/`userdata_old` handling once nothing needs it.

## Not doing
Cross Device Services workarounds; hiding the Phone Link button; faking build identity.
