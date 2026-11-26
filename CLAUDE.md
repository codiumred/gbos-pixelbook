# Notes for an AI assistant (or a new contributor) starting work in this repository

Read this first, then `docs/ROADMAP.md` (what is open and what is undecided) and `docs/omnigul.md` (the Acer port).

## What this is
Builds Googlebook OS (Google's Android 17 desktop build, from Google's own recovery image) for Chromebook-class x86 laptops:
the 2017 Pixelbook (board EVE, `main`) and the Acer Chromebook Plus 515 (board OMNIGUL, branch `omnigul`, `BOARD=omnigul`).
Nothing Google-made is committed or published; every user downloads it from Google. Images (`*.raw`, `*.img`, `*.zip`) are
git-ignored on purpose.

## Hard rules (decided by the owner, do not reopen)
- **No attestation / device-integrity bypass, no faking the build or device identity to Google's servers.** An earlier branch
  (`omnigul-attestation`) tried flag overrides for Cross Device Services; that work was dropped and its files are not to be
  rebuilt. Cross Device Services (Continue On, app mirroring) is left as "does not work". Notification sync works without any
  code of ours.
- Do not hide the notification-tap gray screen or the Phone Link button with hacks; the owner will explain it instead.
- Licences: this repo is MIT. gbos-x86 states no licence and googlebook-anywhere is GPL-3.0: take **ideas only**, write our own
  code. gbos-vm (MIT) and gbos-win-whpx (Apache-2.0) may be reused with attribution in `CREDITS.md`.
- Reversibility first: ChromeOS recovery media and a way back must stay in every plan. See `docs/RESTORE-CHROMEOS.md`.

## Working setup (owner's machines; verify, it may have changed)
- Builds run on an arm64 Ubuntu VM in UTM on the owner's Mac: `ssh <user>@<build-vm>`, source tree `~/gbos` (a plain rsync copy,
  no .git), work area `~/googlebook-pixelbook`. The exact sync/build commands and the traps (the VM's `/tmp` is a 3.7 GB
  tmpfs; never use `pkill -f` over ssh) are in `docs/omnigul.md`, section "Build host workflow".
- The Mac asks for a password for `sudo`, so an assistant cannot write USB sticks: stage the image, verify its checksum,
  hand over the command. `scripts/update_usb_macos.py` writes only changed partitions and reads everything back.
- The Acer is reached with adb over **Wireless debugging** (plain TCP 5555 is loopback-only here); pairing is needed once per boot.
  Screenshots: `adb exec-out screencap -p`. Details: `docs/omnigul.md`.
- QEMU can test installers and boot paths (`qemu/`), but it has no GPU and no KVM on the arm VM: it never reaches
  `sys.boot_completed`. A real boot has the last word.

## The disk layout, and the `GBMAINT` partition
An internal install (`install/install_to_disk.sh`) copies the stick's partition table. `MAINT_GIB` (the Omnigul builder passes
8) makes the **last** n GiB an unused partition named `GBMAINT`, reserved for the future maintenance/update system; userdata
ends before it and `--update` ignores it. **Going back to ChromeOS needs nothing removed**: a ChromeOS recovery USB rewrites the
whole disk and the partition disappears with everything else. See `docs/RESTORE-CHROMEOS.md` before suggesting anything else.

## Verified vs. not
`docs/STATUS.md` and `docs/omnigul.md` tag claims VERIFIED (seen on the device or in its logs) or INFERRED. Keep doing that, and
do not state that something works on hardware that was only run in QEMU.
