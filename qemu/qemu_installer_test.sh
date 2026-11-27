#!/bin/bash
# End-to-end test of the built-in installer: a copy of the image as the USB stick and an empty eMMC, booted the way
# GRUB's "Install to the internal eMMC" entry boots after the user typed ERASE (our kernel + installer.gz, from the
# image's own EFI partition). The installer powers the VM off on success, which ends QEMU.
#   [TARGET=nvme] [MAINT_GIB=n] qemu/qemu_installer_test.sh <image> <work dir> [update]
# TARGET=emmc (default, the Pixelbook) or nvme (the Omnigul): which kind of internal disk QEMU presents; MAINT_GIB is passed
# as gb_maint_gib (space reserved at the end of the disk). SECS is the time limit (default 5400; a 28 GB image under TCG
# on an arm64 host needs more, e.g. 9000).
# Leaves <work dir>/stick.raw (with install-result.txt on its EFI partition) and <work dir>/emmc.img (or nvme.img).
# CHROMEOS=1 [STATE_GIB=n]: the target is a stand-in for the Acer's ChromeOS disk and the installer runs in its "beside ChromeOS" mode;
# afterwards the disk is checked (ChromeOS's partitions and STATE's files as before). Needs sudo (loop devices).
# With "update", the existing <work dir>/emmc.img is updated in place instead of a fresh install.
set -euo pipefail
IMG="${1:?image}"; T="${2:?work dir}"; MODE="${3:-}"
mkdir -p "$T"
cp --sparse=always "$IMG" "$T/stick.raw"
TARGET="${TARGET:-emmc}"
DISK="$T/emmc.img"; [ "$TARGET" = nvme ] && DISK="$T/nvme.img"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${CHROMEOS:-0}" = 1 ] && [ "$MODE" != update ]; then
	# a stand-in for the Acer's disk as ChromeOS leaves it (qemu/chromeos_disk.sh), and the install that keeps ChromeOS
	TARGET=nvme; DISK="$T/nvme.img"
	sudo bash "$HERE/chromeos_disk.sh" make "$DISK"; sudo chown "$(id -u):$(id -g)" "$DISK" "$DISK".expect.*
elif [ "$MODE" != update ]; then
	rm -f "$DISK"; truncate -s 64G "$DISK"
fi
OFF=$(sfdisk -d "$T/stick.raw" | sed -nE 's/.*start= *([0-9]+),.*type=C12A7328.*/\1/p'); OFF=$((OFF * 512))
mcopy -n -i "$T/stick.raw@@$OFF" ::/EFI/GBRUNCH/kernel "$T/kernel"
mcopy -n -i "$T/stick.raw@@$OFF" ::/EFI/GBRUNCH/installer.gz "$T/installer.gz"
UUID=$(sfdisk -d "$T/stick.raw" | sed -nE 's/.*uuid=([0-9A-F-]+), name="boot_a".*/\1/p' | tr 'A-Z' 'a-z')
EXTRA=""; [ "$MODE" = update ] && EXTRA="gb_install=update"
[ "${CHROMEOS:-0}" = 1 ] && [ "$MODE" != update ] && EXTRA="gb_install=beside gb_state_gib=${STATE_GIB:-32}"
[ -n "${MAINT_GIB:-}" ] && [ "$MODE" != update ] && EXTRA="$EXTRA gb_maint_gib=$MAINT_GIB"
if [ "$TARGET" = nvme ]; then TGTDEV="-device nvme,drive=mmc,serial=GBTEST0001"; else TGTDEV="-device sdhci-pci -device emmc,drive=mmc"; fi
start=$(date +%s)
ACCEL="tcg,thread=multi"; CPU=max
[ -w /dev/kvm ] && { ACCEL=kvm; CPU=host; }	# the installer itself needs no Kaby Lake CPU model
timeout "${SECS:-5400}" qemu-system-x86_64 -machine q35 -accel "$ACCEL" -cpu "$CPU" -smp 4 -m 2048 \
	-display none -vga none -serial stdio -monitor none -no-reboot -nic none \
	-kernel "$T/kernel" -initrd "$T/installer.gz" \
	-append "rdinit=/init androidboot.boot_part_uuid=$UUID $EXTRA 8250.nr_uarts=4 console=ttyS0,115200 loglevel=4" \
	-device qemu-xhci,id=xhci -drive "if=none,id=stick,format=raw,file=$T/stick.raw" -device usb-storage,bus=xhci.0,drive=stick \
	-drive "if=none,id=mmc,format=raw,file=$DISK" $TGTDEV \
	> "$T/installer-console.log" 2>&1 || true
echo "QEMU ran $(( $(date +%s) - start )) s"
echo "--- install-result.txt on the stick"
mcopy -n -i "$T/stick.raw@@$OFF" ::/EFI/GBRUNCH/install-result.txt - 2>&1 | head -30
if [ "${CHROMEOS:-0}" = 1 ] && [ "$MODE" != update ]; then
	echo "--- ChromeOS stand-in after the install"
	sudo STATE_GIB="${STATE_GIB:-32}" bash "$HERE/chromeos_disk.sh" verify "$DISK"
fi
