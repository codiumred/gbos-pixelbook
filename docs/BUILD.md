# Step 2: Build the image

You build the image on your own PC. The build downloads Google's official files and combines them with the patches in this
repository. It needs Linux. On Windows, you use WSL2, which runs Linux inside Windows.

The first build takes about 2 hours. A fast PC with a fast disk is quicker.

## What you need

- About **10 GB** of downloads and **130 GB** of free disk space.
- 8 GB of RAM or more. The kernel build uses every processor core.
- A PC with an **x86_64** processor (Intel or AMD). The build runs x86 programs and makes a boot loader for 64-bit x86 UEFI.
  ARM computers are untested and unlikely to work. The build puts programs made for the build PC into the image in a few
  places (the audio helper, the installer's busybox), so an ARM PC would need changes. One user tried Ubuntu arm64 on an
  Apple M1 and it did not work.
- Linux (tested: Ubuntu 26.04) or Windows 10/11 with WSL2. The build needs `erofs-utils` 1.8.5 or newer. Ubuntu 24.04 has an
  older one.
- The Pixelbook's **audio firmware**, from Google's ChromeOS image or copied from your Pixelbook (see [below](#the-audio-firmware)).

## Windows only: install Linux (WSL2)

1. Open **PowerShell** as Administrator.
2. Run this command:

   ```powershell
   wsl --install -d Ubuntu
   ```

3. Restart the PC if Windows asks. Open **Ubuntu** from the Start menu. Create a user name and a password.
4. Keep a window open while the build runs. WSL stops Linux when no window is open, and a stopped Linux kills the build.
5. Do all the work **inside the Linux file system** (for example `/root`), not in `/mnt/c`. Builds on `/mnt/c` are many times slower.

## Install the build tools

The build mounts disk images, so it needs root. In Ubuntu, run `sudo -i` and do **all** the following steps in that root shell.

```sh
apt-get update
apt-get install -y build-essential clang lld llvm bc bison flex libelf-dev libssl-dev libdw-dev zlib1g-dev \
  dwarves cpio kmod lz4 zstd erofs-utils e2fsprogs fdisk mtools attr python3 git curl rsync ca-certificates \
  libclang-dev pkg-config qemu-system-x86 qemu-utils nasm grub-common grub-efi-amd64-bin busybox-static
```

The kernel contains Rust code. It needs the exact Rust version that Google used:

```sh
curl -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain 1.91.1 --component rust-src
. ~/.cargo/env
cargo install --locked bindgen-cli --version 0.72.1
```

Tested versions: clang 21.1.8, rustc 1.91.1, bindgen 0.72.1. A different clang can work. A different Rust version does not,
because the kernel records the exact version.

## The audio firmware

The Pixelbook's audio chip needs firmware files that come from ChromeOS. Without them the build works, but the Pixelbook has
no sound. Use **one** of these two ways to get them.

### Way 1: Download them from Google (no Pixelbook needed)

Run this command on your build PC:

```sh
scripts/extract_chromeos_firmware.sh
```

It downloads Google's official ChromeOS recovery image for the Pixelbook (1.8 GB), takes the audio folder out of it, and puts
it in `<inputs>/chromeos/lib/firmware/intel/avs/`. It checks the result against a pinned hash. The default `<inputs>` folder
is `~/googlebook-pixelbook/inputs`. You need `python3` and `debugfs` (`sudo apt install e2fsprogs`) and about 6 GB of free
disk space while it runs. You can run it at any time, also after you removed ChromeOS from the Pixelbook.

The files are byte-for-byte the same as the ones on a real Pixelbook.

### Way 2: Copy them from the Pixelbook

Do this **before** you remove ChromeOS.

1. On the Pixelbook, sign in to ChromeOS. **Guest mode** works. ChromeOS mounts a USB stick only after sign-in.
2. Insert a USB stick. Open VT2 (see [FIRMWARE.md](FIRMWARE.md#open-a-command-window)). Find the stick's name with
   `ls /media/removable`.
3. Run this command. Replace `STICK` with the name:

   ```sh
   sudo cp -rL /lib/firmware/intel/avs /media/removable/STICK/
   ```

4. On your build PC, copy the folder `avs` to `<inputs>/chromeos/lib/firmware/intel/avs/`.

Keep a second copy of the folder somewhere safe.

## Run the build

```sh
git clone https://github.com/codiumred/gbos-pixelbook.git
cd gbos-pixelbook
./build.sh
```

The result is `~/googlebook-pixelbook/gbrunch-work/eve.raw` (28.7 GB, sparse). It contains Google's software. **Do not share it.**
Continue with [Step 3](INSTALL.md) to write it to a USB stick.

To use other folders, set `WORK=...` (work area) and `INPUTS=...` before you run `./build.sh`.

## What the build does

`build.sh` runs these steps. You can also run each step alone.

1. `scripts/fetch_inputs.sh` downloads and checks Google's recovery image, gbrunch, the AOSP donor image and the kernel
   source. Each file has a pinned hash or commit. A second run reuses the files.
2. `kernel/apply.sh` applies the kernel changes to the source tree. It is safe to run twice.
3. `image/gbrunch_assemble.sh` builds gbrunch's base image from the recovery image. This starts a small virtual machine and
   takes a while.
4. The build reads the kernel configuration from Google's own kernel in that image.
5. `image/build_eve_image.sh` builds our kernel and the fixed audio driver. It then makes the final image: the kernel,
   the first-stage boot files, the firmware, the audio and input files, the security rules, the boot menu and the installer.

## Which Google build gets used

`./build.sh` uses the **last tested** recovery build of the Lenovo "ruby" (`TESTED_BUILD` in `scripts/pins.sh`). Google's newer
builds often have a new kernel, and the build cannot use those until the kernel source in this repository moves to it.
`scripts/fetch_inputs.sh` downloads the build and checks the image against its pinned hash. It keeps each build in its own
file (`ruby-recovery-<build>.raw`); delete the old ones when you need the space.

To use another build, set `RECOVERY_BUILD`:

```sh
RECOVERY_BUILD=latest ./build.sh       # the newest build in Google's catalog
RECOVERY_BUILD=16452207 ./build.sh     # a specific build
```

If you change builds, the next run downloads the new one and assembles it again. You do not have to delete anything. With
`latest`, if Google's catalog cannot be read, the build falls back to the last tested build and says so.

Only the last tested build (`TESTED_BUILD` in `scripts/pins.sh`) has pinned hashes. Any other build is checked in a different
way, and you build it at your own risk: Google can change a build in ways nobody here has seen.

### What changes between builds, and what the build does about it

gbrunch's assembler was made for one build. It checks that build in several places: the hash of the image, the position of
the vendor partition, and the position and hash of the kernel modules it copies. When Google ships a new build, these move
or change, and the assembler stops inside its virtual machine with `AssertionError` (the line in
`native_vendor_in_vm.py` that compares a module hash) or with a failed `dump.erofs`. Nothing is wrong with the image.

The script `image/retarget_kit.py` runs before the assembler (`image/assemble_with_pin.py` calls it). It reads the real positions
and hashes from the new image and gives the assembler those values. In place of the old checks, it makes two that mean something:

- Google's kernel in the image must be the kernel this repository builds from source (`GOOGLE_KERNEL_RELEASE` in
  `scripts/pins.sh`).
- Every module the assembler copies must be there, and built for that kernel.

If both are true, the build goes on. The build prints what it changed (for example `vendor_a offset 6289358848 -> 6286213120`).
If the kernel is a different one, the build stops at once, before the long part, and says so. That needs new kernel source and
a new patch set (`KERNEL_TAG` and the other kernel lines in `scripts/pins.sh`, and `kernel/pixelbook-kernel.patch`). The build
cannot do that for you.

Other things can still break with a new build: SELinux types that `policy/rules.txt` or gbrunch's rules refer to, files the
build reads from the image (`image/build_eve_image.sh`), and the fast-path table of the instruction emulator. They fail loudly,
but later. A build that fits is not a tested build. Boot it before you rely on it.

To find out beforehand whether a build fits, run `scripts/check_recovery.sh [latest|<build>]`. It downloads the build, runs the
same check, and says yes or no. A weekly check on GitHub (`.github/workflows/check-recovery.yml`) does this for each new
build, and opens an issue with the answer. It also tells when gbrunch's upstream changed the files this build depends on.
After you tested a build on a Pixelbook, `scripts/check_recovery.sh <build> --record-tested` records it in `scripts/pins.sh`.

What stays pinned, and why: the **gbrunch** commit (its kit and assembler run as root on your machine, so the build does not
follow upstream on its own), the **donor** image (a fixed AOSP build that Google's updates do not touch), and the
**kernel source** (the source this repository compiles and patches).

## Checks

- `qemu/qemu_eve_uefi_boot.sh <work dir> <log> [seconds]` starts the image in a virtual machine with a Kaby Lake-like CPU.
  The virtual machine has no usable GPU, so Android stops after SurfaceFlinger starts. The test proves the early start-up,
  the module loading and the instruction emulation.
- `make -C isa_emu/test test` compares the emulator with a real processor. It needs a CPU with the emulated instructions.
- The kernel build stops if a symbol version differs from what Google's modules expect.
  `kernel/build_avs_module.sh` refuses an audio module that differs from Google's in its imports, parameters or functions.
