#!/bin/bash
# A stand-in for the Acer Chromebook Plus 515's internal disk as ChromeOS leaves it, for testing the install beside ChromeOS
# (install/install_to_disk.sh --beside-chromeos) without the laptop: the same partition table as the real one (read over adb
# from the Acer, 2026-11-26), a real ext4 STATE with files spread over all of its block groups, random contents in the
# other partitions. Sparse, so a 238 GiB disk takes a few GB. Needs root (loop device, mount).
#   qemu/chromeos_disk.sh make   <disk file>    creates it and writes <disk file>.expect (what verify compares with)
#   qemu/chromeos_disk.sh verify <disk file>    after an install: ChromeOS's partitions and files exactly as before,
#                                               STATE shrunk to STATE_GIB (default 32) and clean, ours appended
set -euo pipefail
CMD="${1:?make|verify}"; DISK="${2:?disk file}"
STATE_GIB="${STATE_GIB:-32}"
LINUX=0FC63DAF-8483-4772-8E79-3D69D8477DE4; KERN=FE3A2A5D-4F32-41A7-B725-ACCC3285A309; ROOT=3CB8E202-3B7E-47DD-8A3C-7FF2A13CFCEC
ESP=C12A7328-F81F-11D2-BA4B-00A0C93EC93B; MINIOS=09845860-705F-4BB5-B16C-8A8A099CAF52
S_START=17321984; S_SIZE=482534030; DISK_SECTORS=500118192
tab() { sfdisk -d "$1" | sed -nE 's/^[^ ]*[^0-9]([0-9]+) : start= *([0-9]+), size= *([0-9]+),.*name="([^"]+)".*/\1 \2 \3 \4/p'; }
norm() { grep ' : start=' | sed -E 's/^[^:]*: //; s/= +/=/g'; }
hash_part() { dd if="$DISK" bs=1M iflag=skip_bytes,count_bytes status=none skip=$(( $1 * 512 )) count=$(( $2 * 512 )) | sha256sum | cut -d' ' -f1; }
OTHERS="KERN-A ROOT-A KERN-B ROOT-B OEM MINIOS-A MINIOS-B POWERWASH-DATA EFI-SYSTEM KERN-C ROOT-C"

case "$CMD" in
make)
	rm -f "$DISK" "$DISK.expect"; truncate -s $(( DISK_SECTORS * 512 )) "$DISK"
	sfdisk -q "$DISK" <<EOF
label: gpt
unit: sectors
first-lba: 34
start=$S_START, size=$S_SIZE, type=$LINUX, name="STATE"
start=405504, size=65536, type=$KERN, name="KERN-A", attrs="GUID:48,56"
start=471040, size=8388608, type=$ROOT, name="ROOT-A"
start=8859648, size=65536, type=$KERN, name="KERN-B", attrs="GUID:48"
start=8925184, size=8388608, type=$ROOT, name="ROOT-B"
start=262208, size=1, type=$KERN, name="KERN-C"
start=262209, size=1, type=$ROOT, name="ROOT-C"
start=266240, size=8192, type=$LINUX, name="OEM"
start=64, size=262144, type=$MINIOS, name="MINIOS-A"
start=499856014, size=262144, type=$MINIOS, name="MINIOS-B"
start=17313792, size=8192, type=$LINUX, name="POWERWASH-DATA"
start=274432, size=131072, type=$ESP, name="EFI-SYSTEM"
EOF
	for n in $OTHERS; do
		read -r st sz < <(tab "$DISK" | awk -v n=$n '$4 == n {print $2, $3}')
		head -c $(( (sz < 32768 ? sz : 32768) * 512 )) /dev/urandom | dd of="$DISK" bs=1M oflag=seek_bytes seek=$(( st * 512 )) conv=notrunc status=none
	done
	mke2fs -F -q -t ext4 -L STATE -E "offset=$(( S_START * 512 )),lazy_itable_init=1,lazy_journal_init=1" "$DISK" $(( S_SIZE / 8 ))
	L="$(losetup -f --show -o $(( S_START * 512 )) --sizelimit $(( S_SIZE * 512 )) "$DISK")"
	M="$(mktemp -d)"; trap 'umount "$M" 2>/dev/null || true; losetup -d "$L" 2>/dev/null || true; rmdir "$M" 2>/dev/null || true' EXIT
	mount "$L" "$M"
	for i in $(seq 1 40); do mkdir "$M/d$i"; head -c 10M /dev/urandom > "$M/d$i/file"; done	# top-level directories land in different block groups
	( cd "$M" && find . -type f | sort | xargs sha256sum ) > "$DISK.expect.files"
	umount "$M"; losetup -d "$L"; trap - EXIT; rmdir "$M"
	sfdisk -d "$DISK" > "$DISK.expect.dump"
	for n in $OTHERS; do read -r st sz < <(tab "$DISK" | awk -v n=$n '$4 == n {print $2, $3}'); echo "$n $(hash_part $st $sz)"; done > "$DISK.expect.hashes"
	echo "made $DISK: $(tab "$DISK" | wc -l) partitions, STATE with $(wc -l < "$DISK.expect.files") files"
	;;
verify)
	fail() { echo "FAIL: $*"; exit 1; }
	AFTER="$(sfdisk -d "$DISK" | norm)"
	before_state="$(norm < "$DISK.expect.dump" | awk '/name="STATE"/' | sed -E "s/size=[0-9]+/size=$(( STATE_GIB * 2097152 ))/")"
	[ "$(echo "$AFTER" | awk '/name="STATE"/')" = "$before_state" ] || fail "STATE is not ${STATE_GIB} GiB at the same place"
	lost="$(norm < "$DISK.expect.dump" | awk '!/name="STATE"/' | grep -vFx -f <(echo "$AFTER") || true)"
	[ -z "$lost" ] || fail "a ChromeOS partition entry changed: $lost"
	while read -r n h; do
		read -r st sz < <(tab "$DISK" | awk -v n=$n '$4 == n {print $2, $3}')
		[ "$(hash_part $st $sz)" = "$h" ] || fail "contents of $n changed"
	done < "$DISK.expect.hashes"
	L="$(losetup -f --show -o $(( S_START * 512 )) --sizelimit $(( STATE_GIB * 2097152 * 512 )) "$DISK")"
	M="$(mktemp -d)"; trap 'umount "$M" 2>/dev/null || true; losetup -d "$L" 2>/dev/null || true; rmdir "$M" 2>/dev/null || true' EXIT
	e2fsck -fn "$L" > /dev/null 2>&1 || fail "STATE does not check clean"
	mount -o ro "$L" "$M"; ( cd "$M" && sha256sum -c --quiet "$DISK.expect.files" ) || fail "STATE's files differ"
	echo "ok: ChromeOS's $(echo "$AFTER" | grep -c .) entries (STATE ${STATE_GIB} GiB, clean, $(wc -l < "$DISK.expect.files") files intact), $(echo "$OTHERS" | wc -w) other partitions byte for byte"
	echo "our partitions after ChromeOS's:"; tab "$DISK" | awk '$1 > 12 {printf "  %2d %-14s start %-10d %6d MiB\n", $1, $4, $2, $3 / 2048}'
	;;
*) echo "usage: $0 make|verify <disk file>"; exit 1 ;;
esac
