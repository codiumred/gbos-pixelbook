#!/bin/bash
# Boot an internally installed disk the way the laptop will after the install: UEFI firmware -> GRUB on the disk's own EFI
# partition -> kernel + initrd, with NO USB stick, the disk presented as an NVMe drive (the Omnigul) or as plain SATA.
#   qemu/qemu_internal_boot.sh <disk image made by qemu/qemu_installer_test.sh> <log> [seconds]
# The disk is opened as a throwaway snapshot. Checks that GRUB found its own disk (boot_part_uuid from the disk, not the stick
# the image was built for), that /data is on the disk (install.cfg), and how far Android's start gets under emulation (no GPU
# here, so the display services cannot finish; everything before that is exercised).
set -euo pipefail
DISK="${1:?disk image}"; LOG="${2:?log}"; SECS="${3:-600}"
CPU="${CPU:-Skylake-Client-noTSX-IBRS}"
VARS="$(mktemp -p "${TMPDIR:-$HOME/scratch}" OVMF_VARS.XXXXXX.fd)"; trap 'rm -f "$VARS"' EXIT
cp /usr/share/OVMF/OVMF_VARS_4M.fd "$VARS"
case "${BUS:-nvme}" in
	nvme) DEV="-device nvme,drive=os,serial=GBINT0001,bootindex=0" ;;
	*)    DEV="-device ich9-ahci,id=ahci -device ide-hd,drive=os,bus=ahci.0,bootindex=0" ;;
esac
timeout "$SECS" qemu-system-x86_64 -machine q35 -accel tcg,thread=multi -cpu "$CPU" -smp "${SMP:-4}" -m "${MEM:-4096}" \
	-display none -vga none -serial stdio -monitor none -no-reboot -nic none \
	-drive "if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd" -drive "if=pflash,format=raw,unit=1,file=$VARS" \
	-drive "if=none,id=os,format=raw,snapshot=on,file=$DISK" $DEV \
	> "$LOG" 2>&1 || true
echo "log: $LOG ($(wc -c < "$LOG") bytes)"
for m in "Linux version" "androidboot.gbdata=disk" "init first stage started" "init second stage started" "apexd: Started" \
	 "starting service 'keystore2'" "starting service 'zygote'" "starting service 'surfaceflinger'" "sys.boot_completed"; do
	printf '  %-44s %s\n' "$m" "$(grep -a -m1 -c "$m" "$LOG" || true)"
done
echo "  mounted /data from the disk:                 $(grep -a -c -E 'mount.*userdata|/data.*ext4|f2fs.*userdata' "$LOG" || true) lines"
echo "  kernel panics:                               $(grep -a -c 'Kernel panic' "$LOG" || true)"
echo "  SIGILL deliveries:                           $(grep -a -c -E 'received SIGILL|signal 4 \(SIGILL\)' "$LOG" || true)"
