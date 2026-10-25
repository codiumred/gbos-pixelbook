# Googlebook OS on the Acer Chromebook Plus 515: what was done

A record of the first weekend of the OMNIGUL port (24-25 October 2026), branch `omnigul`. The working notes, build
commands and hardware table are in [omnigul.md](omnigul.md); this page explains what changed and why.

**Result:** the image boots from a USB stick on the Acer, reaches the desktop and starts Google's setup. Everything
before the second boot is verified from the device's logs; audio, Wi-Fi use, sleep and the keyboard's top row have
not been checked on the laptop yet.

## 1. The laptop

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

## 2. Firmware, and how to go back

MrChromebox's **RW_LEGACY** firmware was installed from ChromeOS in developer mode. It adds a UEFI boot payload
beside the stock firmware; write protection stays on and ChromeOS stays on the disk. At the developer-mode screen,
CTRL+L starts the UEFI payload (then Esc picks the USB stick) and CTRL+D starts ChromeOS.

Going back is a ChromeOS recovery USB (Chromebook Recovery Utility) and leaving developer mode. Nothing on the
internal disk has been changed by Googlebook OS so far.

## 3. A newer Googlebook recovery

The project was pinned to Google's Lenovo "ruby" recovery build 16452207. On this laptop that build forced a system
update at the start of setup, and updates cannot work on these images. Build **16658739** (released about two
days earlier) does not, so the branch moved to it.

Checked before switching: the new build's kernel is byte-identical to the old one (same source commit
`g3938c8d97142`, same hash), all 13 GPU modules gbrunch takes from it are identical, and the partition layout is the
same. Only the Android system and vendor content changed. The pins now live in one file,
`scripts/recovery.env`, shared by the download and assembly steps.

## 4. Re-pinning gbrunch

gbrunch (the base this project uses, MIT-licensed) checks the recovery and everything it takes from it against
values for build 16452207: download URL and hashes, partition offsets and module hashes inside its tool VM's
initramfs, and the kernel and file hashes in its manifest. `image/gbrunch_retarget.py` recomputes each value from
the new recovery (GPT, then the Android super partition's metadata, then the files) and rewrites a local copy of the
kit. Every check in gbrunch's assembler stays in place; only the expected values change.

Two things found on the way: the tool VM's initramfs is three cpio archives back to back, and only the last copy of
each file is used, so every copy is patched; and the manifest also pins the hash of the script being patched.

## 5. The Omnigul image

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
  backlight option) and, for now, the internal installer.

## 6. Building on a Mac

The original build ran on an x86 PC under WSL2. This port was built on an M1 MacBook, in an arm64 Ubuntu 26.10
virtual machine in UTM (6 cores, 8 GB RAM plus an 8 GB swap file, 200 GB disk), driven over SSH. Arm64 Linux in a
VM runs at close to native speed; only x86 code is emulated. A full build takes about 15 minutes: the kernel compiles
in roughly 8, faster than on the PC.

What had to change, and why:

| Problem on an arm64 host | Fix |
|---|---|
| Ubuntu's arm64 archive has no x86 GRUB modules (`grub-efi-amd64-bin`) | Added the amd64 architecture to apt, downloaded the package and unpacked it into `/` |
| The kernel's host tools (objtool, resolve_btfids) failed: the system's arm64 headers use `__u128`, which the kernel tree's own `types.h` lacks | `kernel/build.sh` defines it for host tools on arm64 hosts; the x86 kernel is unaffected |
| Ubuntu 26.10's clang 22 does not match the Rust compiler's LLVM 21, and the kernel's configuration silently dropped Rust support (see section 7) | Installed clang 21; `KERNEL_LLVM=-21` selects it |
| The internal installer's initramfs copies the build machine's own programs, which are arm64 here | Installer left out of this image for now |
| gbrunch's tool VM is x86 | No change: it already runs under QEMU's software emulation, even on x86 hosts |

Not specific to the Mac: the AOSP Cuttlefish download the Pixelbook build uses for a slower-CPU zlib now fails
(Google's endpoint returns 501). This CPU does not need it, so `SKIP_DONOR=1` leaves it out.

On the Mac itself:

- **Writing the stick:** `dd` to the raw device (`/dev/rdiskN`), see [omnigul.md](omnigul.md).
- **Reading the logs:** macOS does not mount the image's log partition and only root may read raw disk partitions,
  so the partition is copied once with `sudo dd if=/dev/rdisk4s33 of=$HOME/.../logs/gblog-runN.img bs=1m`. The copy
  is a FAT image that `hdiutil attach -readonly` mounts without root.

## 7. Bugs found on the laptop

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

## 8. Status

| Area | State |
|---|---|
| Boot from USB, desktop, setup starts | Works (second image) |
| Graphics | Works (i915 with ADL-P firmware) |
| Wi-Fi, Bluetooth | Firmware loads; use not tested yet |
| Touchpad, touchscreen, keyboard | Detected; use not tested yet |
| Top-row keys | Unknown: this is a newer keyboard type than the Pixelbook's; the logger records the key codes |
| Speakers, headphone jack, microphones | Untested (needs the second image's audio fix) |
| Sleep | Blocked on purpose, as on the Pixelbook |
| Internal install | Not built yet |
| Continue On, phone-assisted setup | Not expected to work (same reasons as the Pixelbook) |

## 9. Next steps

1. Check sound, Wi-Fi, input and the top-row keys on the laptop and fix what does not work.
2. An internal install. RW_LEGACY already gives a two-way menu at every start (CTRL+D ChromeOS, CTRL+L Googlebook
   OS), so the question is the disk: either Googlebook OS replaces ChromeOS on the NVMe (the Pixelbook installer's
   approach, adapted from eMMC to NVMe; undone with a ChromeOS recovery USB), or ChromeOS's data partition is shrunk
   and Googlebook OS's partitions are added beside it (true dual boot; the method older ChromeOS dual-boot tools
   used, more work: the boot menu has to find its partitions by name instead of by number, and the image needs its
   own EFI partition beside ChromeOS's).
3. Fold the shared parts of the two board builders together once Omnigul is stable.

## Commits on the branch

| Commit | Change |
|---|---|
| eccf6ba | Hardware notes from the laptop's `chrome://system` export |
| 36a0f8c | Pin the newer recovery (16658739) |
| 60ae561 | `SKIP_DONOR=1`: leave out the Cuttlefish donor |
| 99966ee | Re-pin gbrunch's kit from the recovery itself |
| f0dfb85 | Omnigul image builder (`BOARD=omnigul`) |
| 6b52775 | Build on arm64 hosts (`__u128` for host tools) |
| 00bc433 | Notes: building, writing the stick on macOS, booting |
| e01fe2b | Audio: SOF firmware from ChromeOS, this board's routing |
| 5902ba1 | Refuse a kernel without Rust or ashmem; `KERNEL_LLVM` |
| 47fc419 | Give the audio DSP to SOF |
