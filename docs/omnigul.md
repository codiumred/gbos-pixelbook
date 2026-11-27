# Acer Chromebook Plus 515 (CB515-2H, board OMNIGUL)

Hardware as read from a `chrome://system` export of the target laptop (ChromeOS 154, firmware
`Google_Omnigul.14505.930.0`, not enterprise-managed). Tags: VERIFIED = seen in that export,
INFERRED = reasoning, not yet tested.

| Area | Finding |
|---|---|
| CPU | VERIFIED: Core i3-1305U (Raptor Lake-P, Golden Cove + Gracemont), 8 GB RAM. Flags include `sha_ni avx_vnni gfni vaes vpclmulqdq`; **no `avx_ifma`**. |
| Missing-instruction emulator | INFERRED: only AVX-IFMA is missing (one site each in ~15 Rust binaries, e.g. libinput). The existing `kernel/isa_emu.c` handles it, so keep the kernel patch; it only runs on a trap and should be nearly free here. |
| Storage | VERIFIED: **NVMe** (Apacer 256 GB, PCIe), not eMMC and not UFS. UEFI sees it. `install/install_to_disk.sh` targets `/dev/mmcblk0` and needs a device argument for `/dev/nvme0n1` (partition naming `p1`). |
| Graphics | VERIFIED: Intel UHD (Alder Lake-P GT, PCI 8086:a7xx/ADL-P), ChromeOS loads `adlp_dmc`, `adlp_guc_70`, `tgl_huc`. INFERRED: needs `i915` in Google's kernel or Xe force-probe; check. |
| Wi-Fi | VERIFIED: Intel AX211 (CNVi), firmware `iwlwifi-so-a0-gf-a0-89`. |
| Bluetooth | VERIFIED: Intel USB 8087:0033. |
| Audio | VERIFIED: SOF on Raptor Lake (`sof-rpl.ri`), topology `sof-rpl-rt1019-rt5682.tplg`, machine driver `rpl_rt5682_def`: Realtek rt5682s headset codec + rt1019/rt1015p speaker amp, 0 DMICs in NHLT. Needs `sof-rpl.ri` and that topology (linux-firmware has both). Not the AVS driver used on the Pixelbook. |
| Touchpad | VERIFIED: Synaptics SYNA0000 06CB:91D5 on I2C-HID. |
| Touchscreen | VERIFIED: G2Touch GTCH7503 2A94:A841 on I2C-HID. |
| Webcam | VERIFIED: USB UVC, Quanta 0408:4052. |
| Keyboard / EC | VERIFIED: i8042 keyboard + Chrome EC (`cros_ec_buttons`), same family as the Pixelbook. |
| Security chip | VERIFIED: Cr50 (H1), RW 0.5.377; MrChromebox lists the write-protect method as CR50. |
| Firmware route | RW_LEGACY first (keeps ChromeOS and the stock firmware). Full ROM later, with the stock backup saved off the laptop. |

Not yet known: lid/suspend behaviour, keyboard top-row key map, keyboard backlight, whether Google's kernel
brings up this GPU.

## Building

Same as the Pixelbook (docs/BUILD.md), with the board selected and the Cuttlefish donor left out (its download
endpoint returns 501, and this CPU does not need the baseline zlib it provides):

```sh
sudo env "PATH=$HOME/.cargo/bin:$PATH" HOME=$HOME SKIP_DONOR=1 BOARD=omnigul KERNEL_LLVM=-21 ./build.sh
```

Root is needed for the loop mount in `image/patch_oem.sh`. Output: `$WORK/gbrunch-work/omnigul.raw`.
Builds on an arm64 Linux VM on Apple Silicon (Ubuntu 26.10 tested): the kernel cross-compiles with clang 21
(`apt install clang-21 lld-21 llvm-21`, selected by `KERNEL_LLVM=-21`; Ubuntu 26.10's default clang 22 does not
match rustc 1.91.1's LLVM 21, see below), and the x86 GRUB modules come from the amd64 archive (`dpkg --add-architecture amd64`, then
`apt-get download grub-efi-amd64-bin:amd64` and `dpkg -x` it into `/`).

Audio needs ChromeOS's SOF firmware and topology from the laptop, in `<inputs>/chromeos-omnigul/lib/firmware/intel/`
(`sof/` and `sof-tplg/`). In ChromeOS's developer shell (VT2, user `chronos`) with a USB stick plugged in:
`cp -rL /lib/firmware/intel/sof /lib/firmware/intel/sof-tplg /media/removable/<stick>/`.

VERIFIED (first build, 2026-10-24): all 584 prebuilt modules in vendor_dlkm and system_dlkm match the rebuilt
kernel's symbol versions (`kernel/check_crc.py`), except `rust_binder.ko`, as on the Pixelbook (the built-in C
binder is used).

FIXED (first boot, 2026-10-25): "Android Setup keeps stopping" over a black desktop. The setup wizard crashed in
`Bitmap.asShared()` because `/dev/ashmem` did not exist (`ashmem: Unable to stat ashmem device`). In this kernel
ashmem is a Rust driver (`CONFIG_ASHMEM depends on RUST`), and the first build's `.config` had lost `CONFIG_RUST`:
Kconfig drops an option silently when a dependency fails once, and `kernel/build.sh` reuses `.config`. It now
refuses to build when the shipped configuration has `CONFIG_RUST` or `CONFIG_ASHMEM` and ours does not.

## Writing the USB stick on macOS

```sh
diskutil list                              # find the stick, e.g. /dev/disk4 (external, physical)
diskutil unmountDisk /dev/disk4
sudo dd if=omnigul.raw of=/dev/rdisk4 bs=4m status=progress
diskutil eject /dev/disk4
```

`rdisk` (raw device) is several times faster than `disk`. Check the disk number twice: dd overwrites whatever it is
given.

## Booting (RW_LEGACY)

Power on with the stick plugged in. At the developer-mode screen press **CTRL+L**, then **Esc** at the
MrChromebox/edk2 logo for the boot menu, and pick the USB stick. Never press Space on the developer-mode screen: it
starts a wipe back to verified mode.

## Test sessions: adb (dev builds only)

Build with `GB_DEV_ADB=1` (off by default) to have developer options and debugging switched on at boot.

FOUND ON HARDWARE (2026-11-26): adbd's plain TCP listener on port 5555 binds to `127.0.0.1` only (`/proc/net/tcp` shows
`0100007F:15B3`), so another machine always gets "connection refused", even though the port is announced over mDNS. The
reachable path is **Wireless debugging** (TLS, random port, announced as `_adb-tls-connect`). With `/data` in RAM it must be
paired again after every boot:

1. On the laptop: Settings > Developer options > Wireless debugging on, then "Pair device with pairing code".
2. On the Mac: `adb pair <host>:<pairing port> <code>`; then `adb mdns services` shows the connect port;
   `adb connect <ip>:<connect port>`. The laptop's mDNS name is `Android_XXXXXXXX.local` (it changes every boot), found with
   `dns-sd -B _adb-tls-pairing._tcp local`.
3. Screenshots: `adb exec-out screencap -p > shot.png`; `adb shell input tap X Y` drives the UI.

A USB-C cable between two laptops gives no adb: both ends are USB hosts. Not in a hand-over build: build again without the
variable. `scripts/update_usb_macos.py` rewrites `/oem` each time, so switching a stick between variants takes seconds.

### Skipping the setup wizard (dev builds only)

`GB_DEV_SKIP_SETUP=1` makes a test boot mark setup as finished and stop the wizard (sets `device_provisioned` and
`user_setup_complete`, force-stops both wizard packages), so it lands on the desktop with no network and no update screen.
Join Wi-Fi from the desktop and add the Google account from Settings when a test needs them. UNTESTED on hardware as of
2026-11-26. Never in a hand-over build.

### Why setup shows "Update device"

Read from the wizard's own script (`wizard_script_connect_and_update_flow` in SetupWizardDesktopPrebuilt): after Wi-Fi it
runs `PRE_CHECKIN_AND_UPDATE` (marked REQUIRED: Google check-in, OTA check, early update). If Google's servers offer a newer
system image than the installed build, it goes to `OTA_UPDATE`, then Settings' system-update page, and only "if it returns
unexpectedly" continues to the early-update step. The recovery catalog does not track over-the-air builds, so a newer OTA
can exist than the newest recovery image; the build is then "old" in Google's eyes even though it is the newest we can
download. Updates cannot be applied to these images. Ways past it without touching anything server-side: close or go back
from the update page (the script is built to carry on), or skip the Wi-Fi step (the script has a "skip" result that leads
to its no-network flow) and join Wi-Fi and sign in from the desktop afterwards. Neither is verified yet.

### Update screen: what is actually going on, and the way around it (found on hardware, 2026-11-26)

- This image has **no `update_engine`** (Android's A/B update service). Play services crashes with
  `IllegalStateException: Failed to find update_engine` as soon as its update component runs after the first check-in. An
  over-the-air update can therefore never be applied here, so the first-run wizard's REQUIRED "Update device" step is a dead end.
- The wizard's **"finish setup later" flow does not have that step** (`ota_update` is `ifLifecycle="default"`). Launching it
  (`am start --user 10 -n com.google.android.setupwizard/.deferred.DeferredTrampolineActivity`) shows "Finish Googlebook
  setup" (Start / Remind me later), then "Set up using another device" (Skip), then "Getting your device ready...", then the
  Google **Sign in** page. Verified by screenshots up to the sign-in page; nothing was entered.
- `GB_SETUP_DEFERRED` (on by default since 2026-11-26; `GB_SETUP_DEFERRED=0` turns it off) makes first boot do that automatically: if setup is not complete, mark it complete, stop the
  first-run wizard and open the deferred flow. Nothing is blocked from or faked to Google. Confirmed at first boot on the Acer
  (2026-11-26: the service ran at boot and opened the deferred flow).

## Build host workflow (the owner's setup, 2026-11-26)

Builds run on an arm64 Ubuntu 26.10 VM (UTM on an Apple-silicon Mac, 6 cores, 8 GB RAM + swap, ~190 GB disk), reached with
`ssh <user>@<build-vm>` (key login, passwordless sudo). Layout there: `~/gbos` is a plain copy of this repository (no `.git`);
`~/googlebook-pixelbook` is the work area and holds the inputs, `kernel-out/` and `gbrunch-work/omnigul.raw`.

From the repository root on the Mac (dry-run first with `-n -i`: `--delete` removes files on the VM):

    rsync -az --delete --exclude=.git --exclude=__pycache__ --exclude=.DS_Store --exclude='*.raw' --exclude='*.img' \
      --exclude='*.bin' --exclude='*.zip' --exclude='*.mhtml' --exclude=/omnigul/ --exclude=/logs/ --exclude=/evidence/ \
      ./ <user>@<build-vm>:~/gbos/
    ssh <user>@<build-vm> 'cd ~/gbos && sudo env "PATH=$HOME/.cargo/bin:$PATH" HOME=$HOME SKIP_DONOR=1 \
      BOARD=omnigul KERNEL_LLVM=-21 ./build.sh'

A rebuild with an unchanged kernel takes about 90 seconds; the first build took 15 minutes. Copy the result back with
`rsync -t --sparse --partial <user>@<build-vm>:googlebook-pixelbook/gbrunch-work/omnigul.raw ./omnigul-<build>.raw` and compare
`shasum -a 256` with `sha256sum` on the VM.

Traps: the VM's `/tmp` is a 3.7 GB tmpfs, so big scratch files go in `~/scratch`; `pkill -f <name>` over ssh kills the ssh
command itself because its own command line contains the name; run long jobs with `nohup` and poll a log; `sudo` on the Mac
needs a password, so writing the USB stick (`scripts/update_usb_macos.py`, or `dd` to `/dev/rdiskN`) is done by the owner.
The VM has the `amd64` architecture added to apt (needed for the GRUB modules and for `install/make_x86_sysroot.sh`).

## Internal install, tested in QEMU (2026-11-26)

`qemu/qemu_installer_test.sh` (with `TARGET=nvme MAINT_GIB=8 SECS=9000`) installs the image onto an emulated 64 GB NVMe disk in
about 21 minutes under TCG; `qemu/qemu_internal_boot.sh <disk>` then boots that disk with no stick: UEFI, GRUB from the disk's
own EFI partition, `gbdata=disk` from `install.cfg`, Android init through zygote and surfaceflinger, `/data` mounted from the
disk, no panics. Not yet run on the Acer.

## Internal install beside ChromeOS (decided 2026-11-26, built and tested in QEMU; **does not work on the Acer**, see below)

VERIFIED 2026-11-27 on the Acer: the check stops with `/dev/nvme0n1p1 contains a LVM2_member file system`. ChromeOS's STATE is an LVM
physical volume here, not ext4, so it cannot be shrunk by this method. The installer now refuses non-ext4 STATE with a clear message
(commit 42b743d); the owner chose the classic install (erases ChromeOS, recovery USB made). The rest of this section holds for ext4 ChromeOS only.

The owner chose to keep ChromeOS as a one-key fallback for his father instead of wiping it. Design and checks:
- **Disk (read over adb from the Acer):** STATE (partition 1, 230 GiB) lies between ChromeOS's small partitions and `MINIOS-B`,
  which is the last partition. The installer shrinks STATE's ext4 with `resize2fs` (after `e2fsck`, refusing unless the file
  system is clean and its files fit into `STATE_GIB` with 2 GiB to spare), then `sfdisk -N 1` shrinks the partition and
  `sfdisk --append` adds ours. Afterwards it checks that every other ChromeOS entry is unchanged and that STATE still checks
  clean. System partitions take about 13.7 GiB, userdata about 176 GiB, `GBMAINT` 8 GiB.
- **Name and type clashes:** the image's gbrunch layout reuses ChromeOS partition names (`KERN-A`, `KERN-B`, `ROOT-B`, `KERN-C`,
  `ROOT-C`, `OEM`, `EFI-SYSTEM`) and two ChromeOS partition types (kernel, firmware). ChromeOS's scripts search partitions by
  label and the firmware by type, so the beside install leaves those out (Android's fstab only uses `GBVENDOR`, `GBRUNCH`, `boot`,
  `init_boot`, `vendor_boot`, `vbmeta`, `metadata`, `misc`, `userdata` and `super`, none of them clash) and renames our EFI partition `GB-ESP`.
- **Boot:** GRUB reads `/EFI/GBRUNCH/install.cfg` first; it sets `gb_data=disk` and `gb_bootpart=gpt<n>` (boot_a's number), and only
  then probes boot_a's UUID. A classic install writes no `gb_bootpart`, the default stays `gpt13`.
- **Unverified on the laptop:** which entry the firmware's boot menu shows for our EFI partition; ChromeOS's own boot after its
  STATE was shrunk; shrinking time on a full 230 GB file system. `--plan` (boot menu: "Check the internal disk first") is the first
  thing to run on the real disk: it only reads (`e2fsck -fn`, `resize2fs -P`) and shows the table it would write.
- **Tests:** `install/test_layout.sh` tests 5 to 8 (plan changes nothing; ChromeOS's entries, partition contents and STATE's files
  unchanged; an update keeps the saved table; the saved table restores the original layout; five refusals write nothing) and
  `CHROMEOS=1 STATE_GIB=32 MAINT_GIB=8 SECS=9000 qemu/qemu_installer_test.sh <image> <work dir>` on a sparse 238 GiB stand-in disk
  with the Acer's real partition table (`qemu/chromeos_disk.sh`).
