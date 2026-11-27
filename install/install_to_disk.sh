#!/bin/bash
# Install Googlebook OS from the USB stick (or a built image file) onto another disk, normally the Pixelbook's
# internal eMMC or the Omnigul's NVMe, with persistent app data. Run as root on Linux: from a Linux live USB on the
# laptop, or through the installer boot entry (install/initramfs).
#
#   install/install_to_disk.sh [--yes] [--update] [--beside-chromeos [--plan]] <source> <target>
#     source   the Googlebook USB stick (e.g. /dev/sda) or an image file built by build.sh (eve.raw)
#     target   the disk to install to (on the Pixelbook: /dev/mmcblk0; on the Omnigul: /dev/nvme0n1)
#     --update the target already holds an install made by this script: replace only the system partitions with the
#              source's and keep everything else (partition table and IDs, app data, metadata, security stores, logs).
#              Refused unless the target has the same system partitions (same names and sizes).
#     --beside-chromeos
#              keep ChromeOS: the target is a Chromebook's disk as ChromeOS left it. Its data partition (STATE) is
#              checked and shrunk to STATE_GIB (default 32 GiB, the files in it are kept if they fit), and Googlebook OS is
#              installed in the space that frees up, after everything that is already there. Nothing of ChromeOS's other
#              partitions is touched. Our partitions that would clash with ChromeOS's names or types (KERN-A, ROOT-B, OEM,
#              the ChromeOS-typed ones) are left out, and our EFI partition is called GB-ESP. The table as it was before
#              is saved (see below). Refused unless the target looks like an unmodified ChromeOS disk.
#     --plan   with --beside-chromeos: check everything, print what would happen and stop; writes nothing.
#
# What it does, in order (nothing is written before the confirmation):
#   1. reads the source partition table and checks it is a Googlebook image from this project
#   2. writes the same partition table to the target with fresh partition UUIDs, and userdata grown to the end
#      (beside ChromeOS: saves the old table, checks and shrinks STATE, appends our partitions to the existing table)
#   3. copies every partition except userdata (and unused leftovers of gbrunch's layout); partitions written
#      at run time (metadata, misc, security stores, logs) get their pristine contents instead of the stick's
#   4. formats userdata the way Android's own first boot does
#   5. writes /EFI/GBRUNCH/install.cfg on the target's EFI partition: /data on disk instead of in RAM (beside ChromeOS:
#      also which partition number is boot_a, and a copy of the old partition table next to it, chromeos-table.sfdisk)
#   6. reads everything back and compares checksums
# Environment: INSTALL_ALLOW_FILE_TARGET=1 lets <target> be a regular file (tests); MIN_DATA_GIB (default 16);
# MAINT_GIB=<n> (default 0) leaves n GiB at the very end of a fresh install unused, as an extra partition named GBMAINT
# (userdata ends before it). It is for the maintenance/update system, which is not part of this script: reserving the space
# at install time is the safe moment, shrinking an ext4 holding someone's data later is not. --update ignores GBMAINT.
# STATE_GIB=<n> (default 32) is the size ChromeOS's data partition is shrunk to with --beside-chromeos.
set -euo pipefail
YES=0; UPDATE=0; BESIDE=0; PLAN=0
while [ $# -gt 0 ]; do
	case "$1" in
		--yes) YES=1; shift ;;
		--update) UPDATE=1; shift ;;
		--beside-chromeos) BESIDE=1; shift ;;
		--plan) PLAN=1; shift ;;
		*) break ;;
	esac
done
SRC="${1:?usage: install_to_disk.sh [--yes] [--update] [--beside-chromeos [--plan]] <source> <target>}"; DST="${2:?target disk}"
MIN_DATA_GIB="${MIN_DATA_GIB:-16}"
MAINT_GIB="${MAINT_GIB:-0}"
STATE_GIB="${STATE_GIB:-32}"
for v in MAINT_GIB STATE_GIB MIN_DATA_GIB; do
	case "${!v}" in ''|*[!0-9]*) echo "ERROR: $v must be a whole number of GiB, not '${!v}'"; exit 1 ;; esac
done
LOG="${INSTALL_LOG:-/tmp/googlebook-install.log}"
say() { echo "$*" | tee -a "$LOG"; }
die() { say "ERROR: $*"; exit 1; }
: > "$LOG" 2>/dev/null || LOG=/dev/null
[ $PLAN = 0 ] || [ $BESIDE = 1 ] || die "--plan is only for --beside-chromeos"
[ $UPDATE = 0 ] || [ $BESIDE = 0 ] || die "--update and --beside-chromeos cannot be combined (an update finds the layout by itself)"

[ "$(id -u)" = 0 ] || die "run as root"
TOOLS="sfdisk dd sha256sum gzip mcopy mke2fs tune2fs blockdev"
[ $BESIDE = 0 ] || TOOLS="$TOOLS e2fsck resize2fs"
for t in $TOOLS; do command -v $t >/dev/null || die "missing tool: $t"; done
[ -e "$SRC" ] || die "source $SRC not found"
[ -e "$DST" ] || die "target $DST not found"
[ "$(readlink -f "$SRC")" != "$(readlink -f "$DST")" ] || die "source and target are the same"
if [ -b "$DST" ]; then
	grep -qE "^$(readlink -f "$DST")(p?[0-9]+)? " /proc/mounts && die "$DST (or one of its partitions) is mounted"
	TSIZE=$(blockdev --getsize64 "$DST")
elif [ "${INSTALL_ALLOW_FILE_TARGET:-0}" = 1 ] && [ -f "$DST" ]; then
	TSIZE=$(stat -c %s "$DST")
else
	die "target must be a disk (block device)"
fi

# --- 1. source layout ---------------------------------------------------------------------------------------------
TABLE="$(sfdisk -d "$SRC")" || die "cannot read the partition table of $SRC"
# one line per partition: number start size name, in partition-number order
parse() { sed -nE 's/^[^ ]*[^0-9]([0-9]+) : start= *([0-9]+), size= *([0-9]+),.*name="([^"]+)".*/\1 \2 \3 \4/p' | sort -n; }
PARTS="$(echo "$TABLE" | parse)"
pstart() { echo "$PARTS" | awk -v n="$1" '$4 == n {print $2}'; }
psize()  { echo "$PARTS" | awk -v n="$1" '$4 == n {print $3}'; }
pnum()   { echo "$PARTS" | awk -v n="$1" '$4 == n {print $1}'; }
for n in EFI-SYSTEM super boot_a GBRUNCH GBVENDOR GBLOG userdata; do [ -n "$(pstart $n)" ] || die "source has no $n partition: not a Googlebook image"; done
[ "$(pnum boot_a)" = 13 ] || die "boot_a is not partition 13 (the boot menu relies on it)"
COUNT=$(echo "$PARTS" | wc -l)
[ "$(echo "$PARTS" | awk '{print $1}' | tr '\n' ' ')" = "$(seq -s ' ' 1 "$COUNT") " ] || die "partition numbers are not 1..$COUNT"
UD_START=$(pstart userdata)
[ "$UD_START" = "$(echo "$PARTS" | awk '{print $2}' | sort -n | tail -1)" ] || die "userdata is not the last partition"
ESP_SRC=$(( $(pstart EFI-SYSTEM) * 512 ))
mcopy -i "$SRC@@$ESP_SRC" ::/EFI/GBRUNCH/pristine/metadata.img.gz - > /dev/null 2>&1 \
	|| die "source has no pristine runtime partitions (/EFI/GBRUNCH/pristine): built before installer support"

# --- 1b. target layout and which kind of install this is ---------------------------------------------------------------
# classic: the target gets exactly the source's table (everything on it is erased). beside: our partitions are appended
# to a ChromeOS table, left out where they would clash with ChromeOS's (names that ChromeOS's own scripts search for, and
# the ChromeOS-only partition types), and our EFI partition is renamed. An --update finds out from the target which one.
CHROMEOS_NAMES="KERN-A KERN-B KERN-C ROOT-B ROOT-C OEM RWFW-A RWFW-B"
tparts() { { sfdisk -d "$DST" 2>/dev/null || true; } | parse; }
tget() { echo "$TPARTS" | awk -v n="$1" -v c="$2" '$4 == n {print $c}'; }
TPARTS="$(tparts)"
LAYOUT=classic; [ $BESIDE = 0 ] || LAYOUT=beside
if [ $UPDATE = 1 ]; then
	[ -n "$TPARTS" ] || die "target has no partition table: use a fresh install instead of --update"
	[ -z "$(tget GB-ESP 1)" ] || LAYOUT=beside
fi
ESPN=EFI-SYSTEM; [ $LAYOUT = classic ] || ESPN=GB-ESP
tname() { if [ "$1" = EFI-SYSTEM ]; then echo "$ESPN"; else echo "$1"; fi; }
SKIP="userdata userdata_old GBVENDOR_OLD"
[ $LAYOUT = classic ] || SKIP="$SKIP $CHROMEOS_NAMES"
align() { echo $(( ($1 + 2047) / 2048 * 2048 )); }
SECT_GIB=2097152

if [ $LAYOUT = classic ]; then
	DATA_BYTES=$(( TSIZE - UD_START * 512 - 1024 * 1024 - (MAINT_GIB << 30) ))
	[ $UPDATE = 1 ] || [ $DATA_BYTES -ge $(( MIN_DATA_GIB << 30 )) ] || die "target too small: $((TSIZE >> 30)) GiB (needs $(( (UD_START * 512 >> 30) + MIN_DATA_GIB )) GiB)"
	if [ $UPDATE = 1 ]; then
		# same entries at the same places; only userdata may differ in size (it was grown to fill the disk)
		[ "$(echo "$TPARTS" | awk '$4 != "userdata" && $4 != "GBMAINT" {print $1, $2, $3, $4}')" = "$(echo "$PARTS" | awk '$4 != "userdata" {print $1, $2, $3, $4}')" ] \
			&& [ "$(echo "$TPARTS" | awk '$4 == "userdata" {print $1, $2}')" = "$(echo "$PARTS" | awk '$4 == "userdata" {print $1, $2}')" ] \
			|| die "target layout differs from the source: an update cannot keep its data; a fresh install is needed"
	fi
else
	KEPT="$(echo "$PARTS" | awk -v skip=" $SKIP " 'index(skip, " " $4 " ") == 0' | sort -k2 -n)"
	if [ $UPDATE = 1 ]; then
		# every system partition of the source must exist on the target with the same size (positions may differ)
		while read -r num start size name; do
			[ "$(tget "$(tname "$name")" 3)" = "$size" ] || die "target has no $(tname "$name") partition of the source's size: an update cannot keep its data; a fresh install is needed"
		done <<< "$KEPT"
		[ -n "$(tget userdata 2)" ] || die "target has no userdata partition"
	fi
fi

# --- 1c. beside ChromeOS: what the disk looks like and what would change ----------------------------------------------------
S_START=""; S_SIZE=""; STATE_DEV=""; STATE_LOOP=""
open_state() {	# sets STATE_DEV to the node (or loop device, for a file target) of ChromeOS's data partition
	if [ -b "$DST" ]; then
		local d sys want have
		d="$(readlink -f "$DST")"
		case "$d" in *[0-9]) STATE_DEV="${d}p1" ;; *) STATE_DEV="${d}1" ;; esac
		# The installer's /dev was filled by mdev at start. After the table is rewritten and re-read the kernel may give
		# partition 1 a new device number, and the old node then points at something else (seen: an e2fsck of the old node
		# at the end of an install failed with "bad magic"). So make the node match what sysfs says now.
		sys="/sys/class/block/${STATE_DEV##*/}/dev"
		if [ -r "$sys" ]; then
			want="$(cat "$sys")"
			have=""; [ -b "$STATE_DEV" ] && have="$(( 0x$(stat -c %t "$STATE_DEV") )):$(( 0x$(stat -c %T "$STATE_DEV") ))"
			if [ "$want" != "$have" ]; then
				rm -f "$STATE_DEV"
				mknod "$STATE_DEV" b "${want%%:*}" "${want##*:}" 2>/dev/null || true
			fi
		fi
		[ -b "$STATE_DEV" ] || die "cannot find ChromeOS's data partition ($STATE_DEV)"
	else
		command -v losetup >/dev/null || die "missing tool: losetup"
		STATE_LOOP="$(losetup --find --show -o $(( S_START * 512 )) --sizelimit $(( S_SIZE * 512 )) "$DST")" || die "losetup failed"
		STATE_DEV="$STATE_LOOP"
	fi
}
close_state() { if [ -n "$STATE_LOOP" ]; then losetup -d "$STATE_LOOP" || true; STATE_LOOP=""; fi; }
trap close_state EXIT
dumpline() {	# <name> <start> <size>: the source's table line for that partition, moved, without uuid, EFI partition renamed
	echo "$TABLE" | awk -v n="$1" 'index($0, "name=\"" n "\"")' | head -1 | \
		sed -E "s/^[^:]*: //; s/start= *[0-9]+/start=$2/; s/size= *[0-9]+/size=$3/; s/, uuid=[0-9A-Fa-f-]+//; s/name=\"EFI-SYSTEM\"/name=\"GB-ESP\"/"
}
if [ $LAYOUT = beside ] && [ $UPDATE = 0 ]; then
	for n in STATE KERN-A ROOT-A KERN-B ROOT-B EFI-SYSTEM; do
		[ -n "$(tget $n 2)" ] || die "the target does not look like a ChromeOS disk (no $n partition); nothing was written"
	done
	[ -z "$(tget GB-ESP 2)" ] && [ -z "$(tget GBMAINT 2)" ] && [ -z "$(tget boot_a 2)" ] \
		|| die "the target already has Googlebook OS on it: use an update, or a recovery stick to start over; nothing was written"
	[ "$(tget STATE 1)" = 1 ] || die "ChromeOS's STATE is not partition 1; nothing was written"
	S_START=$(tget STATE 2); S_SIZE=$(tget STATE 3)
	LAST_LBA=$(sfdisk -d "$DST" | sed -n 's/^last-lba: *//p')
	[ -n "$LAST_LBA" ] || die "cannot read the end of the disk"
	# the free space is bounded by the next partition after STATE (ChromeOS's MINIOS-B on the Acer) or the end of the disk
	NEXT=$(echo "$TPARTS" | awk -v s="$S_START" '$2 > s {print $2}' | sort -n | head -1)
	LIMIT=$(( ${NEXT:-$((LAST_LBA + 1))} / 2048 * 2048 ))
	NEW_STATE=$(( STATE_GIB * SECT_GIB ))
	[ "$S_SIZE" -gt "$NEW_STATE" ] || die "ChromeOS's data partition is only $(( S_SIZE / SECT_GIB )) GiB; STATE_GIB=$STATE_GIB would not shrink it"
	FREE_START=$(align $(( S_START + NEW_STATE )))
	# our partitions in the source's disk order, each aligned to 1 MiB; userdata takes what is left before GBMAINT
	cur=$FREE_START; NEWSCRIPT=""
	while read -r num start size name; do
		cur=$(align "$cur")
		NEWSCRIPT+="$(dumpline "$name" "$cur" "$size")"$'\n'
		cur=$(( cur + size ))
	done <<< "$KEPT"
	UD_NEW_START=$(align "$cur")
	UD_NEW_SIZE=$(( (LIMIT - MAINT_GIB * SECT_GIB - UD_NEW_START) / 2048 * 2048 ))
	[ $(( UD_NEW_SIZE * 512 )) -ge $(( MIN_DATA_GIB << 30 )) ] || die "not enough room: app data would get $(( UD_NEW_SIZE / SECT_GIB )) GiB (needs $MIN_DATA_GIB); lower STATE_GIB or MAINT_GIB; nothing was written"
	NEWSCRIPT+="$(dumpline userdata "$UD_NEW_START" "$UD_NEW_SIZE")"$'\n'
	if [ "$MAINT_GIB" -gt 0 ]; then
		NEWSCRIPT+="start=$(( LIMIT - MAINT_GIB * SECT_GIB )), size=$(( MAINT_GIB * SECT_GIB )), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=\"GBMAINT\""$'\n'
	fi
	# ChromeOS's data: is the file system healthy, and does what is in it fit into STATE_GIB? (read only)
	open_state
	# Newer ChromeOS keeps its data in an LVM volume group inside this partition, not a plain ext4: it cannot be shrunk here
	fstype="$(blkid -o value -s TYPE "$STATE_DEV" 2>/dev/null || true)"
	case "$fstype" in
		ext2|ext3|ext4) ;;
		*) die "ChromeOS's data partition is '${fstype:-unknown}', not ext4 (newer ChromeOS keeps its data in LVM), so it cannot be shrunk safely; nothing was written. Use the install that erases ChromeOS, and keep a ChromeOS recovery USB stick" ;;
	esac
	rc=0; e2fsck -fn "$STATE_DEV" >> "$LOG" 2>&1 || rc=$?
	[ $rc = 0 ] || die "ChromeOS's data partition has file system errors (e2fsck exit $rc). Start ChromeOS, shut it down normally (not by the power button) and try again; nothing was written"
	MINBLK=$(resize2fs -f -P "$STATE_DEV" 2>&1 | sed -n 's/.*minimum size of the filesystem: *//p')
	BLKSZ=$(tune2fs -l "$STATE_DEV" 2>/dev/null | sed -n 's/^Block size: *//p')
	close_state
	[ -n "$MINBLK" ] && [ -n "$BLKSZ" ] || die "cannot tell how much of ChromeOS's data partition is in use; nothing was written"
	MIN_STATE_BYTES=$(( MINBLK * BLKSZ ))
	[ $(( MIN_STATE_BYTES + (2 << 30) )) -le $(( NEW_STATE * 512 )) ] \
		|| die "ChromeOS's data takes $(( MIN_STATE_BYTES >> 30 )) GiB; it does not fit into STATE_GIB=$STATE_GIB with room to spare (needs 2 GiB more than it holds). Raise STATE_GIB or erase ChromeOS's data (powerwash) first; nothing was written"
fi

# --- confirmation ---------------------------------------------------------------------------------------------------
say "source: $SRC"
say "target: $DST  ($((TSIZE / 1000000000)) GB)"
[ -b "$DST" ] && command -v lsblk >/dev/null && lsblk -dno MODEL,SIZE,TRAN "$DST" 2>/dev/null | sed 's/^/        /' | tee -a "$LOG"
if [ $UPDATE = 1 ]; then
	say "UPDATE: the system partitions on $DST are replaced; app data and settings are kept."
	WORD=UPDATE
elif [ $LAYOUT = beside ]; then
	say "INSTALL BESIDE CHROMEOS: ChromeOS stays and keeps working; it is only made smaller."
	say "ChromeOS data partition (STATE): $(( S_SIZE / SECT_GIB )) GiB -> $STATE_GIB GiB (it holds $(( MIN_STATE_BYTES >> 20 )) MiB; its files are kept)"
	say "Googlebook OS system partitions: $(echo "$KEPT" | awk '{s += $3} END {print int(s / 2048)}') MiB"
	say "app data (userdata): $(( UD_NEW_SIZE / SECT_GIB )) GiB"
	[ "$MAINT_GIB" -gt 0 ] && say "reserved for the maintenance system (GBMAINT): $MAINT_GIB GiB at the end of the free space"
	say "the old partition table is saved on the new EFI partition and on the source as chromeos-table.sfdisk"
	WORD=INSTALL
else
	say "app data (userdata): $((DATA_BYTES >> 30)) GiB on the target"
	[ "$MAINT_GIB" -gt 0 ] && say "reserved for the maintenance system (GBMAINT): $MAINT_GIB GiB at the end of the disk"
	say "EVERYTHING ON $DST WILL BE ERASED."
	WORD=ERASE
fi
if [ $PLAN = 1 ]; then
	say "new partitions (start sector, size in MiB):"
	echo "$NEWSCRIPT" | sed -nE 's/^start=([0-9]+), size=([0-9]+),.*name="([^"]+)".*/\1 \2 \3/p' | \
		awk '{printf "  %-26s start %-11s %7d MiB\n", $3, $1, $2 / 2048}' | tee -a "$LOG"
	say "plan only: nothing was written."
	exit 0
fi
if [ $YES != 1 ]; then
	printf 'Type %s to continue: ' "$WORD"; read -r answer
	[ "$answer" = "$WORD" ] || die "cancelled"
fi

# --- 2. partition table ---------------------------------------------------------------------------------------------
# Same entries, types, names and attributes; no uuid/label-id so sfdisk creates fresh ones (an internal disk with the
# stick's UUIDs would confuse Android's boot-device lookup whenever the stick is plugged in). userdata gets no size:
# it fills the disk. Lines without a device name are numbered in order, which is the source's order.
KEEP_TABLE=/tmp/gb-chromeos-table.sfdisk
if [ $UPDATE = 1 ]; then
	say "keeping the partition table"
elif [ $LAYOUT = beside ]; then
	say "saving the partition table ChromeOS left"
	sfdisk -d "$DST" > "$KEEP_TABLE" || die "cannot read the target's partition table"
	# on the source first: if anything goes wrong later this is the copy that survives; the new disk's own EFI partition
	# gets one at the end
	mcopy -o -i "$SRC@@$ESP_SRC" "$KEEP_TABLE" ::/EFI/GBRUNCH/chromeos-table.sfdisk || die "cannot save the old partition table on the source; nothing was written"
	norm() { grep ' : start=' | sed -E 's/^[^:]*: //; s/= +/=/g'; }
	BEFORE="$(norm < "$KEEP_TABLE")"
	say "checking and shrinking ChromeOS's data partition to $STATE_GIB GiB (this can take a few minutes)"
	open_state
	rc=0; e2fsck -fp "$STATE_DEV" >> "$LOG" 2>&1 || rc=$?
	[ $rc -le 1 ] || die "e2fsck of ChromeOS's data partition failed (exit $rc); the partition table was not changed"
	resize2fs "$STATE_DEV" "${NEW_STATE}s" >> "$LOG" 2>&1 || die "resize2fs failed (see $LOG); the partition table was not changed, ChromeOS's data partition may need a ChromeOS recovery"
	rc=0; e2fsck -fn "$STATE_DEV" >> "$LOG" 2>&1 || rc=$?
	[ $rc = 0 ] || die "ChromeOS's data partition does not check clean after shrinking (exit $rc); the partition table was not changed"
	close_state
	say "writing partition table"
	echo ", $NEW_STATE" | sfdisk -q --no-reread -N 1 "$DST" >> "$LOG" 2>&1 || die "sfdisk could not resize STATE (see $LOG)"
	echo "$NEWSCRIPT" | sfdisk -q --no-reread --append "$DST" >> "$LOG" 2>&1 || die "sfdisk could not add our partitions (see $LOG); restore the table from chromeos-table.sfdisk on the USB stick"
	# every partition ChromeOS had must be exactly as before, except STATE which got smaller
	AFTER="$(sfdisk -d "$DST" | norm)"
	WANT_STATE="$(echo "$BEFORE" | awk '/name="STATE"/' | sed -E "s/size=[0-9]+/size=$NEW_STATE/")"
	[ "$(echo "$AFTER" | awk '/name="STATE"/')" = "$WANT_STATE" ] || die "STATE is not as expected after the table change; restore the table from chromeos-table.sfdisk on the USB stick"
	lost="$(echo "$BEFORE" | awk '!/name="STATE"/' | grep -vFx -f <(echo "$AFTER") || true)"
	[ -z "$lost" ] || die "a ChromeOS partition changed in the table write: $lost -- restore the table from chromeos-table.sfdisk on the USB stick"
	if [ -b "$DST" ]; then blockdev --rereadpt "$DST" 2>/dev/null || true; fi
else
	say "writing partition table"
	if [ "$MAINT_GIB" -gt 0 ]; then
		# userdata gets an explicit size that ends 1 MiB-aligned before the reserved partition at the end of the disk
		UD_SECTORS=$(( (DATA_BYTES / 1048576) * 2048 ))
		MAINT_START=$(( UD_START + UD_SECTORS )); MAINT_SECTORS=$(( MAINT_GIB * 2097152 ))
		UD_SIZE_EDIT="s/, size= *[0-9]+/, size=$UD_SECTORS/"
	else
		UD_SIZE_EDIT="s/, size= *[0-9]+//"
	fi
	SCRIPT="$(echo "$TABLE" | grep -E '^(label|unit|first-lba|sector-size):' ; \
		echo "$TABLE" | grep -E '^[^ ]* : start=' | sed -E 's/^[^:]*: //; s/, uuid=[0-9A-Fa-f-]+//' | \
		sed -E "/name=\"userdata\"/ $UD_SIZE_EDIT"; \
		[ "$MAINT_GIB" -gt 0 ] && echo "start=$MAINT_START, size=$MAINT_SECTORS, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=\"GBMAINT\"" || true)"
	if [ -b "$DST" ]; then
		wipefs -a -q "$DST" 2>/dev/null || true
		echo "$SCRIPT" | sfdisk -q --wipe always "$DST" >> "$LOG" 2>&1 || die "sfdisk failed (see $LOG)"
		blockdev --rereadpt "$DST" 2>/dev/null || true
	else
		echo "$SCRIPT" | sfdisk -q "$DST" >> "$LOG" 2>&1 || die "sfdisk failed (see $LOG)"
	fi
fi
TPARTS="$(tparts)"
if [ $LAYOUT = classic ]; then
	[ "$(echo "$TPARTS" | awk '$4 != "userdata" && $4 != "GBMAINT" {print $1, $2, $3, $4}')" = "$(echo "$PARTS" | awk '$4 != "userdata" {print $1, $2, $3, $4}')" ] \
		|| die "new partition table does not match the source layout"
	[ "$(echo "$TPARTS" | awk '$4 == "boot_a" {print $1}')" = 13 ] || die "boot_a did not end up as partition 13"
else
	while read -r num start size name; do
		[ "$(tget "$(tname "$name")" 3)" = "$size" ] || die "new partition table has no $(tname "$name") of the source's size"
	done <<< "$KEPT"
	[ -n "$(tget boot_a 1)" ] || die "boot_a is missing from the new partition table"
fi
TUD_SIZE=$(tget userdata 3); TUD_START=$(tget userdata 2)

# --- 3. copy ----------------------------------------------------------------------------------------------------------
copy() {	# <source start sector> <target start sector> <sectors>
	dd if="$SRC" of="$DST" bs=4M iflag=skip_bytes,count_bytes oflag=seek_bytes conv=notrunc,fsync status=none \
		skip=$(( $1 * 512 )) seek=$(( $2 * 512 )) count=$(( $3 * 512 ))
}
zero() {	# <target start sector> <sectors>
	dd if=/dev/zero of="$DST" bs=4M oflag=seek_bytes iflag=count_bytes conv=notrunc,fsync status=none \
		seek=$(( $1 * 512 )) count=$(( $2 * 512 ))
}
RUNTIME_ZERO="misc desktop_security_persist desktop_security_storage frp_persist"
RUNTIME_PRISTINE="metadata GBLOG"
if [ $UPDATE = 1 ]; then	# keep the target's run-time state
	SKIP="$SKIP $RUNTIME_ZERO $RUNTIME_PRISTINE"; RUNTIME_ZERO=""; RUNTIME_PRISTINE=""
fi
ESP_DST=$(( $(tget "$ESPN" 2) * 512 ))
if [ $UPDATE = 1 ] && [ $LAYOUT = beside ]; then
	# the update overwrites the EFI partition with the stick's: keep the saved ChromeOS table that lives on it
	mcopy -i "$DST@@$ESP_DST" ::/EFI/GBRUNCH/chromeos-table.sfdisk "$KEEP_TABLE" 2>/dev/null || rm -f "$KEEP_TABLE"
fi
total=0; for p in $(echo "$PARTS" | awk '{print $4}'); do case " $SKIP $RUNTIME_ZERO $RUNTIME_PRISTINE " in *" $p "*) ;; *) total=$(( total + $(psize $p) )); esac; done
done_s=0
while read -r num start size name; do
	case " $SKIP " in *" $name "*) continue ;; esac
	tstart=$(tget "$(tname "$name")" 2)
	case " $RUNTIME_ZERO " in
		*" $name "*) say "  $name: zeroed (pristine state)"; zero "$tstart" "$size"; continue ;;
	esac
	case " $RUNTIME_PRISTINE " in
		*" $name "*)
			say "  $name: pristine copy"
			zero "$tstart" "$size"
			mcopy -i "$SRC@@$ESP_SRC" "::/EFI/GBRUNCH/pristine/$name.img.gz" - | gzip -dc | \
				dd of="$DST" bs=4M oflag=seek_bytes conv=notrunc,fsync status=none seek=$(( tstart * 512 ))
			continue ;;
	esac
	done_s=$(( done_s + size ))
	say "  $name: $(( size / 2048 )) MiB  [$(( done_s * 100 / total ))%]"
	copy "$start" "$tstart" "$size"
done <<< "$PARTS"

# --- 4. userdata -----------------------------------------------------------------------------------------------------
# nodiscard: an erase of the whole partition first is slow on some media (QEMU writes zeros) and not needed: Android
# trims free space during idle maintenance.
if [ $UPDATE = 1 ]; then
	say "keeping userdata ($(( TUD_SIZE / 2097152 )) GiB)"
else
say "formatting userdata ($(( TUD_SIZE / 2097152 )) GiB)"
FEATS="has_journal,ext_attr,dir_index,filetype,extent,casefold,sparse_super,large_file,huge_file,uninit_bg,dir_nlink,extra_isize,quota,project,verity,^resize_inode,^flex_bg,^metadata_csum,^64bit,^orphan_file"
mke2fs -F -q -t ext4 -b 4096 -I 512 -i 16384 -m 2 -J size=64 -O "$FEATS" \
	-E "encoding=utf8,offset=$(( TUD_START * 512 )),quotatype=usrquota:grpquota:prjquota,nodiscard" "$DST" $(( TUD_SIZE / 8 )) >> "$LOG" 2>&1 \
	|| die "mke2fs failed (see $LOG)"
tune2fs -g 1065 "$DST?offset=$(( TUD_START * 512 ))" > /dev/null 2>&1 || true	# Android's reserved-blocks group (best effort)
fi

# --- 5. boot settings ------------------------------------------------------------------------------------------------
{
	printf '# written by install_to_disk.sh on %s: this disk keeps app data on its userdata partition\nset gb_data=disk\n' "$(date -u +%F)"
	# the boot menu finds boot_a by its number in the partition table: it is 13 only on a classic install
	[ $LAYOUT = classic ] || printf 'set gb_bootpart=gpt%s\n' "$(tget boot_a 1)"
} > /tmp/gb-install.cfg
mcopy -o -i "$DST@@$ESP_DST" /tmp/gb-install.cfg ::/EFI/GBRUNCH/install.cfg || die "cannot write install.cfg"
rm -f /tmp/gb-install.cfg
if [ $LAYOUT = beside ] && [ -s "$KEEP_TABLE" ]; then
	mcopy -o -i "$DST@@$ESP_DST" "$KEEP_TABLE" ::/EFI/GBRUNCH/chromeos-table.sfdisk || die "cannot save the old partition table on the new EFI partition"
fi

# --- 6. verify ----------------------------------------------------------------------------------------------------------
say "verifying"
sync
hash_range() { dd if="$1" bs=4M iflag=skip_bytes,count_bytes status=none skip=$(( $2 * 512 )) count=$(( $3 * 512 )) | sha256sum | cut -d' ' -f1; }
while read -r num start size name; do
	case " $SKIP $RUNTIME_ZERO $RUNTIME_PRISTINE EFI-SYSTEM " in *" $name "*) continue ;; esac
	[ "$(hash_range "$SRC" "$start" "$size")" = "$(hash_range "$DST" "$(tget "$(tname "$name")" 2)" "$size")" ] || die "verification failed for $name"
done <<< "$PARTS"
mcopy -i "$DST@@$ESP_DST" ::/EFI/GBRUNCH/kernel - | sha256sum | cut -d' ' -f1 > /tmp/gb-k1
mcopy -i "$SRC@@$ESP_SRC" ::/EFI/GBRUNCH/kernel - | sha256sum | cut -d' ' -f1 > /tmp/gb-k2
cmp -s /tmp/gb-k1 /tmp/gb-k2 || die "verification failed for the EFI partition"
rm -f /tmp/gb-k1 /tmp/gb-k2
if [ $LAYOUT = beside ] && [ $UPDATE = 0 ]; then
	open_state
	rc=0; e2fsck -fn "$STATE_DEV" >> "$LOG" 2>&1 || rc=$?
	close_state
	[ $rc = 0 ] || die "ChromeOS's data partition does not check clean at the end (exit $rc)"
fi
if [ $UPDATE = 1 ]; then
	say "done: Googlebook OS on $DST updated, data kept. Remove the USB stick and restart."
elif [ $LAYOUT = beside ]; then
	say "done: Googlebook OS installed on $DST next to ChromeOS. Remove the USB stick and restart."
else
	say "done: Googlebook OS installed on $DST. Remove the USB stick and restart."
fi
