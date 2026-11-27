#!/bin/bash
# /init of the installer initramfs (install/build_installer_initramfs.sh). Started by GRUB's "Install to the internal
# disk" entry after the user typed ERASE there. The target is the internal NVMe disk when there is one (the Omnigul),
# otherwise the eMMC (the Pixelbook); gb_target=<device name, e.g. nvme0n1> on the kernel command line overrides that,
# and gb_maint_gib=<n> reserves n GiB at the end of the disk for the maintenance system (see install_to_disk.sh). Google's kernel has no text console on the screen, so this runs
# without output: the screen keeps showing GRUB's last message. The result goes to the USB stick's EFI partition
# (/EFI/GBRUNCH/install-result.txt and install-log.txt), which the stick's boot menu shows on its next start.
# Success: power off. Failure: restart (into the stick's menu, which then shows what went wrong).
export PATH=/bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t tmpfs tmpfs /tmp
mount -t tmpfs -o mode=0755 tmpfs /dev
mdev -s
LOG=/tmp/install.log
log() { echo "$(date -u +%T) $*" | tee -a "$LOG"; }
log "installer started: $(cat /proc/cmdline)"

# the eMMC controller driver (Google's vendor modules, not built into the kernel). Only present for the Pixelbook: NVMe and
# USB storage are built into the kernel.
for m in cqhci sdhci-uhs2 sdhci-pci; do [ -f "/modules/$m.ko" ] && { insmod "/modules/$m.ko" >> "$LOG" 2>&1 || log "insmod $m failed"; }; done
tgt_pref="$(sed -n 's/.*gb_target=\([^ ]*\).*/\1/p' /proc/cmdline)"

want="$(sed -n 's/.*androidboot\.boot_part_uuid=\([^ ]*\).*/\1/p' /proc/cmdline | tr 'A-Z' 'a-z')"
SRC=""; TGT=""
for i in $(seq 1 30); do	# USB and eMMC devices appear asynchronously
	mdev -s
	for d in /sys/block/*; do
		n="${d##*/}"
		case "$n" in loop*|ram*|zram*|mmcblk*boot*|mmcblk*rpmb) continue ;; esac
		[ -b "/dev/$n" ] || continue
		u="$(sfdisk -d "/dev/$n" 2>/dev/null | sed -nE 's/^[^ ]*[^0-9]13 : .*uuid=([0-9A-Fa-f-]+).*/\1/p' | tr 'A-Z' 'a-z')"
		[ -n "$want" ] && [ "$u" = "$want" ] && SRC="/dev/$n"
	done
	if [ -n "$tgt_pref" ]; then
		[ -b "/dev/$tgt_pref" ] && TGT="/dev/$tgt_pref"
	elif [ -b /dev/nvme0n1 ]; then TGT=/dev/nvme0n1
	elif [ -b /dev/mmcblk0 ] && [ "$(cat /sys/block/mmcblk0/device/type 2>/dev/null)" = MMC ]; then TGT=/dev/mmcblk0; fi
	[ -n "$SRC" ] && [ -n "$TGT" ] && break
	sleep 1
done
log "source=$SRC target=$TGT"
[ -n "$SRC" ] && [ -n "$TGT" ] || { log "block devices: $(ls /sys/block | tr "
" " ")"; ls -l /dev | grep -E "sd|mmc|nvme" >> "$LOG"; for d in /sys/block/sd* /sys/block/mmcblk* /sys/block/nvme*; do [ -e "$d" ] && log "$d: $(cat $d/size 2>/dev/null) sectors, dev=$(cat $d/dev 2>/dev/null)"; done; }

result() {	# <text>: write result and log to the stick's EFI partition
	[ -n "$SRC" ] || return
	local esp
	esp=$(( $(sfdisk -d "$SRC" | sed -nE 's/.*start= *([0-9]+),.*type=C12A7328.*/\1/p') * 512 ))
	printf '%s\n' "$1" > /tmp/install-result.txt
	tail -n 25 "$LOG" >> /tmp/install-result.txt
	mcopy -o -i "$SRC@@$esp" /tmp/install-result.txt ::/EFI/GBRUNCH/install-result.txt
	mcopy -o -i "$SRC@@$esp" "$LOG" ::/EFI/GBRUNCH/install-log.txt
	sync
}

if [ -z "$SRC" ] || [ -z "$TGT" ]; then
	log "could not find the USB stick ($want) or the internal disk"
	result "INSTALL FAILED: the USB stick or the internal disk was not found. Nothing was written."
	sleep 3; reboot -f
fi
if [ "$SRC" = "$TGT" ]; then
	result "INSTALL FAILED: started from the internal disk itself. Nothing was written."
	sleep 3; reboot -f
fi

# gb_install=update: replace the system on the internal disk (the installer sees by itself whether ChromeOS is beside it);
# gb_install=beside: install next to ChromeOS, shrinking its data partition to gb_state_gib GiB; nothing: erase the disk.
MODE=""; grep -q "gb_install=update" /proc/cmdline && MODE=--update
grep -q "gb_install=beside" /proc/cmdline && MODE=--beside-chromeos
# gb_install=plan: the same checks as beside, then stop. Writes nothing to the internal disk; the result is shown by the stick's menu.
PLAN=""; grep -q "gb_install=plan" /proc/cmdline && { PLAN=1; MODE="--beside-chromeos --plan"; }
log "mode: ${MODE:-fresh install, everything erased}"
MAINT_GIB="$(sed -n 's/.*gb_maint_gib=\([0-9]*\).*/\1/p' /proc/cmdline)"
STATE_GIB="$(sed -n 's/.*gb_state_gib=\([0-9]*\).*/\1/p' /proc/cmdline)"
if MAINT_GIB="${MAINT_GIB:-0}" STATE_GIB="${STATE_GIB:-32}" INSTALL_LOG=/tmp/install-steps.log bash /installer/install_to_disk.sh --yes $MODE "$SRC" "$TGT" >> "$LOG" 2>&1; then
	cat /tmp/install-steps.log >> "$LOG" 2>/dev/null
	if [ -n "$PLAN" ]; then
		result "CHECK PASSED $(date -u '+%F %T UTC'): nothing was written to the internal disk. The installation would do this:"
		sync; sleep 2; reboot -f
	fi
	case "$MODE" in --update) what="UPDATE SUCCEEDED" ;; *) what="INSTALL SUCCEEDED" ;; esac
	result "$what $(date -u '+%F %T UTC'): Googlebook OS is on the internal disk. Remove the USB stick and turn the computer on."
	sync; sleep 2; poweroff -f
else
	cat /tmp/install-steps.log >> "$LOG" 2>/dev/null
	result "INSTALL FAILED $(date -u '+%F %T UTC')${PLAN:+ (it was only a check, nothing was written)}: see the lines below and /EFI/GBRUNCH/install-log.txt on this USB stick."
	sleep 3; reboot -f
fi
