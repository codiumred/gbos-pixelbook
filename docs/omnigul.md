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

## Background: the first weekend of the port

Moved here from the old `omnigul-summary.md`; the sections above are newer and win where they differ.

### The laptop

Read from a `chrome://system` export taken in ChromeOS before anything was changed:

| | |
|---|---|
| Model | Acer Chromebook Plus 515 (CB515-2H), board OMNIGUL, family Brya |
| CPU | Intel Core i3-1305U (Raptor Lake), 8 GB RAM |
| Storage | 256 GB NVMe (not eMMC, not UFS as some units of this model have) |
| Graphics | Intel UHD (Alder Lake-P, 8086:a7a9) |
| Wi-Fi / Bluetooth | Intel AX211 (CNVi) / Intel 8087:0033 |
| Audio | SOF DSP, Realtek rt5682s headset codec, rt1019 speaker amplifiers |
| Input | i8042 keyboard with Chrome EC, Synaptics I2C touchpad, G2Touch touchscreen |
| Security chip | Cr50 |

The biggest difference from the Pixelbook: this CPU has the instructions Google's build expects (GFNI, AVX-VNNI,
SHA-NI, VAES). Only AVX-IFMA is missing, for a handful of sites the existing emulator already covers, so the
Pixelbook's main performance cost does not apply here.

### Firmware, and how to go back

MrChromebox's **RW_LEGACY** firmware was installed from ChromeOS in developer mode. It adds a UEFI boot payload
beside the stock firmware; write protection stays on and ChromeOS stays on the disk. At the developer-mode screen,
CTRL+L starts the UEFI payload (then Esc picks the USB stick) and CTRL+D starts ChromeOS.

Going back is a ChromeOS recovery USB (Chromebook Recovery Utility) and leaving developer mode. Nothing on the
internal disk has been changed by Googlebook OS so far.

### A newer Googlebook recovery

The project was pinned to Google's Lenovo "ruby" recovery build 16452207. On this laptop that build forced a system
update at the start of setup, and updates cannot work on these images. Build **16658739** (released about two
days earlier) does not, so the branch moved to it.

Checked before switching: the new build's kernel is byte-identical to the old one (same source commit
`g3938c8d97142`, same hash), all 13 GPU modules gbrunch takes from it are identical, and the partition layout is the
same. Only the Android system and vendor content changed. The pins now live in one file,
`scripts/recovery.env`, shared by the download and assembly steps.

### Re-pinning gbrunch

gbrunch (the base this project uses, MIT-licensed) checks the recovery and everything it takes from it against
values for build 16452207: download URL and hashes, partition offsets and module hashes inside its tool VM's
initramfs, and the kernel and file hashes in its manifest. `image/gbrunch_retarget.py` recomputes each value from
the new recovery (GPT, then the Android super partition's metadata, then the files) and rewrites a local copy of the
kit. Every check in gbrunch's assembler stays in place; only the expected values change.

Two things found on the way: the tool VM's initramfs is three cpio archives back to back, and only the last copy of
each file is used, so every copy is patched; and the manifest also pins the hash of the script being patched.

### The Omnigul image

`image/build_omnigul_image.sh` (selected with `BOARD=omnigul`) follows the Pixelbook builder and reuses its kernel
(Google's 6.18 source with i915 and the instruction emulator). What differs:

- **Drivers:** Google's vendor partitions already contain almost every driver this laptop needs (SOF audio for this
  chip generation and this board's codec and amplifier, I2C touch devices, Chromebook top-row keys, Wi-Fi,
  Bluetooth). Googlebook OS inherits ChromeOS's hardware support, which is why so little had to be added.
- **Firmware added:** GPU (ADL-P display, GuC, HuC), Wi-Fi and Bluetooth from linux-firmware, file names taken from
  the laptop's own ChromeOS logs; audio DSP firmware and topology copied from the laptop's ChromeOS, since the
  topology for this board is not published elsewhere.
- **Audio routing:** Google's configuration already maps a card named `sof-rt5682`, but for the Lenovo, whose PCM
  numbers differ (speaker and headset swapped, HDMI offset). `audio/sof_omnigul/` keeps Google's settings for the
  shared headset codec and uses this laptop's numbering and speaker controls.
- **Left out:** everything Pixelbook-specific (AVS audio driver fix, headset helper, baseline zlib, key map,
  backlight option) (the internal installer was added later, see above).

### Building on a Mac

The original build ran on an x86 PC under WSL2. This port was built on an M1 MacBook, in an arm64 Ubuntu 26.10
virtual machine in UTM (6 cores, 8 GB RAM plus an 8 GB swap file, 200 GB disk), driven over SSH. Arm64 Linux in a
VM runs at close to native speed; only x86 code is emulated. A full build takes about 15 minutes: the kernel compiles
in roughly 8, faster than on the PC.

What had to change, and why:

| Problem on an arm64 host | Fix |
|---|---|
| Ubuntu's arm64 archive has no x86 GRUB modules (`grub-efi-amd64-bin`) | Added the amd64 architecture to apt, downloaded the package and unpacked it into `/` |
| The kernel's host tools (objtool, resolve_btfids) failed: the system's arm64 headers use `__u128`, which the kernel tree's own `types.h` lacks | `kernel/build.sh` defines it for host tools on arm64 hosts; the x86 kernel is unaffected |
| Ubuntu 26.10's clang 22 does not match the Rust compiler's LLVM 21, and the kernel's configuration silently dropped Rust support (see "Bugs found on the laptop" below) | Installed clang 21; `KERNEL_LLVM=-21` selects it |
| The internal installer's initramfs copies the build machine's own programs, which are arm64 here | `install/make_x86_sysroot.sh` unpacks an x86-64 sysroot and the initramfs is built from that |
| gbrunch's tool VM is x86 | No change: it already runs under QEMU's software emulation, even on x86 hosts |

Not specific to the Mac: the AOSP Cuttlefish download the Pixelbook build uses for a slower-CPU zlib now fails
(Google's endpoint returns 501). This CPU does not need it, so `SKIP_DONOR=1` leaves it out.

On the Mac itself:

- **Writing the stick:** `dd` to the raw device (`/dev/rdiskN`), see [omnigul.md](omnigul.md).
- **Reading the logs:** macOS does not mount the image's log partition and only root may read raw disk partitions,
  so the partition is copied once with `sudo dd if=/dev/rdisk4s33 of=$HOME/.../logs/gblog-runN.img bs=1m`. The copy
  is a FAT image that `hdiutil attach -readonly` mounts without root.

### Bugs found on the laptop

**First boot: "Android Setup keeps stopping" over a black desktop.** The setup wizard crashed about 285 times in a row
with "Failed to create shared Bitmap!": `/dev/ashmem` did not exist. In this kernel ashmem is written in Rust, and
the first build's configuration had lost Rust support (the clang/LLVM mismatch above, during the first configuration
run). The kernel's configuration system drops an option without a message when one of its dependencies fails, and
the build reused that configuration afterwards. Fixed by rebuilding with clang 21 from a fresh configuration;
`kernel/build.sh` now refuses to build a kernel that lacks Rust or ashmem when Google's has them.

**First boot: no sound card.** Google's vendor partition ships two Intel audio DSP drivers. The AVS driver (the one
the Pixelbook uses) loaded first, took the DSP and failed, since it has no firmware for this chip. ChromeOS runs this
laptop on SOF; the kernel command line now selects SOF and keeps AVS from loading.

Verified in the first boot's logs: GPU firmware loaded and graphics running, Wi-Fi firmware loaded, Bluetooth
firmware and configuration loaded, every input device present (keyboard, touchpad, touchscreen, lid, power button),
no instruction-emulation traps. All 584 of Google's prebuilt kernel modules match the rebuilt kernel's symbol
versions, except Google's Rust binder module, as on the Pixelbook (the built-in C binder is used).
