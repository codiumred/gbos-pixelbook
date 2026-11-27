#!/bin/bash
# Fast logic test of install/install_to_disk.sh on a tiny made-up Googlebook image and files as disks (about 10 seconds, no
# root needed beyond what sfdisk/mke2fs need on files, no QEMU). Checks: a fresh install with a reserved GBMAINT partition
# gets the right table (userdata ends before GBMAINT, GBMAINT is last, boot_a is still number 13), an --update keeps
# userdata and ignores GBMAINT, and an --update on a table that really differs is refused. Tests 5 to 8 cover the install
# beside ChromeOS on a made-up Chromebook disk (ChromeOS's partition names and types, a real ext4 STATE with files that
# have to be moved when it shrinks): a plan changes nothing, the install keeps every ChromeOS partition byte for byte and
# STATE's files, an update afterwards works, and refusals write nothing. Needs root (loop devices, mount).
# The real boot-time test is qemu/qemu_installer_test.sh.
#   sudo install/test_layout.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
SRC="$T/src.raw"; DST="$T/dst.raw"
MIB=2048
truncate -s 400M "$SRC"
# 14 partitions: boot_a must be number 13 and userdata the last one, as in the real image
sfdisk -q "$SRC" <<EOF
label: gpt
unit: sectors
first-lba: 2048
start=$((1*MIB)),   size=$((64*MIB)), type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI-SYSTEM"
start=$((65*MIB)),  size=$((16*MIB)), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="super"
start=$((81*MIB)),  size=$((4*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="GBRUNCH"
start=$((85*MIB)),  size=$((4*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="GBVENDOR"
start=$((89*MIB)),  size=$((4*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="GBLOG"
start=$((93*MIB)),  size=$((1*MIB)),  type=FE3A2A5D-4F32-41A7-B725-ACCC3285A309, name="KERN-A"
start=$((94*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="OEM"
start=$((95*MIB)),  size=$((1*MIB)),  type=CAB6E88E-ABF3-4102-A07A-D4BB9BE3C1D3, name="RWFW-A"
start=$((96*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x9"
start=$((97*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x10"
start=$((98*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x11"
start=$((99*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x12"
start=$((100*MIB)), size=$((8*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="boot_a"
start=$((108*MIB)), size=$((100*MIB)), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="userdata"
EOF
# fill the ESP: a kernel file and the pristine runtime partitions the installer insists on
mformat -i "$SRC@@$((1*MIB*512))" -F ::
mmd -i "$SRC@@$((1*MIB*512))" ::/EFI ::/EFI/GBRUNCH ::/EFI/GBRUNCH/pristine
echo "kernel" > "$T/k"; mcopy -i "$SRC@@$((1*MIB*512))" "$T/k" ::/EFI/GBRUNCH/kernel
head -c 100000 /dev/zero | gzip -9n > "$T/z.gz"
mcopy -i "$SRC@@$((1*MIB*512))" "$T/z.gz" ::/EFI/GBRUNCH/pristine/metadata.img.gz
mcopy -i "$SRC@@$((1*MIB*512))" "$T/z.gz" ::/EFI/GBRUNCH/pristine/GBLOG.img.gz
head -c 3000000 /dev/urandom | dd of="$SRC" bs=1M seek=65 conv=notrunc status=none     # something in super

fail() { echo "FAIL: $*"; exit 1; }
tab() { sfdisk -d "$1" | sed -nE 's/^[^ ]*[^0-9]([0-9]+) : start= *([0-9]+), size= *([0-9]+),.*name="([^"]+)".*/\1 \2 \3 \4/p'; }
run() { INSTALL_ALLOW_FILE_TARGET=1 INSTALL_LOG="$T/log" MIN_DATA_GIB="${MIN_DATA_GIB:-0}" bash "$HERE/install_to_disk.sh" --yes "$@" > "$T/out" 2>&1; }

echo "== 1. fresh install, 2 GiB reserved, 4 GiB target"
truncate -s 4G "$DST"
MAINT_GIB=2 run "$SRC" "$DST" || { cat "$T/out"; fail "install failed"; }
tab "$DST" > "$T/t1"
[ "$(awk '$4=="boot_a"{print $1}' "$T/t1")" = 13 ] || fail "boot_a is not 13"
[ "$(awk 'END{print $4}' "$T/t1")" = GBMAINT ] || fail "GBMAINT is not the last partition"
[ "$(awk '$4=="GBMAINT"{print $3}' "$T/t1")" = $((2*1024*MIB)) ] || fail "GBMAINT is not 2 GiB"
ud_end=$(awk '$4=="userdata"{print $2+$3}' "$T/t1"); mt_start=$(awk '$4=="GBMAINT"{print $2}' "$T/t1")
[ "$ud_end" -le "$mt_start" ] || fail "userdata overlaps GBMAINT ($ud_end > $mt_start)"
last=$(awk '$4=="GBMAINT"{print $2+$3}' "$T/t1"); [ "$last" -le $((4*1024*MIB - 2048)) ] || fail "GBMAINT runs past the end of the disk"
echo "   ok: boot_a=13, userdata ends at $ud_end, GBMAINT starts at $mt_start, 2 GiB, last"

echo "== 2. fresh install without a reservation still fills the disk (no GBMAINT)"
truncate -s 0 "$DST"; truncate -s 4G "$DST"
run "$SRC" "$DST" || { cat "$T/out"; fail "plain install failed"; }
tab "$DST" | awk '{print $4}' | grep -qx GBMAINT && fail "GBMAINT appeared without MAINT_GIB"
echo "   ok"

echo "== 3. --update on the reserved layout keeps userdata and ignores GBMAINT"
truncate -s 0 "$DST"; truncate -s 4G "$DST"
MAINT_GIB=2 run "$SRC" "$DST" || fail "reinstall failed"
echo "PRECIOUS" | dd of="$DST" bs=1M seek=$(( $(tab "$DST" | awk '$4=="userdata"{print $2}') / MIB + 20 )) conv=notrunc status=none
run --update "$SRC" "$DST" || { cat "$T/out"; fail "--update was refused on a reserved layout"; }
tab "$DST" | grep -q GBMAINT || fail "GBMAINT vanished in the update"
# (no grep -q: it would close the pipe early and pipefail would count dd's SIGPIPE as a failure)
dd if="$DST" bs=1M skip=$(( $(tab "$DST" | awk '$4=="userdata"{print $2}') / MIB + 20 )) count=1 status=none | grep -a PRECIOUS > /dev/null || fail "user data was not kept"
echo "   ok: update succeeded, GBMAINT still there, data kept"

echo "== 4. --update is refused when a system partition moved"
sfdisk -d "$DST" | sed -E 's/(name="boot_a")/\1/' > /dev/null
sfdisk --delete "$DST" 3 2>/dev/null; echo 'start=2048, size=2048, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="GBRUNCH"' | sfdisk -q --append "$DST" 2>/dev/null || true
if run --update "$SRC" "$DST"; then fail "--update accepted a changed layout"; fi
echo "   ok: refused"

# ---- beside ChromeOS --------------------------------------------------------------------------------------------------
[ "$(id -u)" = 0 ] || { echo "(tests 5 to 8 need root: skipped)"; echo "ALL PASSED (1 to 4)"; exit 0; }
CHR="$T/chromeos.raw"
STATE_OFF=$((200*MIB*512)); STATE_BYTES=$((4096*1024*1024))
norm() { grep ' : start=' | sed -E 's/^[^:]*: //; s/= +/=/g'; }
pr() { awk -v n="$1" '$4 == n {print $2, $3}' "$2"; }
range_hash() { dd if="$CHR" bs=1M iflag=skip_bytes,count_bytes status=none skip=$(($1*512)) count=$(($2*512)) | sha256sum | cut -d' ' -f1; }
make_chromeos() {	# the Acer's layout shape, scaled down to an 8 GiB disk; random contents in everything but STATE
	rm -f "$CHR"; truncate -s 8G "$CHR"
	sfdisk -q "$CHR" <<EOF2
label: gpt
unit: sectors
first-lba: 34
start=$((200*MIB)),  size=$((4096*MIB)), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="STATE"
start=$((100*MIB)),  size=$((16*MIB)),   type=FE3A2A5D-4F32-41A7-B725-ACCC3285A309, name="KERN-A", attrs="GUID:48,56"
start=$((116*MIB)),  size=$((16*MIB)),   type=3CB8E202-3B7E-47DD-8A3C-7FF2A13CFCEC, name="ROOT-A"
start=$((132*MIB)),  size=$((16*MIB)),   type=FE3A2A5D-4F32-41A7-B725-ACCC3285A309, name="KERN-B", attrs="GUID:48"
start=$((148*MIB)),  size=$((16*MIB)),   type=3CB8E202-3B7E-47DD-8A3C-7FF2A13CFCEC, name="ROOT-B"
start=$((17*MIB)),   size=1,             type=FE3A2A5D-4F32-41A7-B725-ACCC3285A309, name="KERN-C"
start=$((17*MIB+1)), size=1,             type=3CB8E202-3B7E-47DD-8A3C-7FF2A13CFCEC, name="ROOT-C"
start=$((18*MIB)),   size=$((16*MIB)),   type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="OEM"
start=$((1*MIB)),    size=$((16*MIB)),   type=09845860-705F-4BB5-B16C-8A8A099CAF52, name="MINIOS-A"
start=$((7700*MIB)), size=$((128*MIB)),  type=09845860-705F-4BB5-B16C-8A8A099CAF52, name="MINIOS-B"
start=$((164*MIB)),  size=$((16*MIB)),   type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="POWERWASH-DATA"
start=$((34*MIB)),   size=$((64*MIB)),   type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI-SYSTEM"
EOF2
	tab "$CHR" > "$T/c0"
	for n in KERN-A ROOT-A KERN-B ROOT-B OEM MINIOS-A MINIOS-B POWERWASH-DATA EFI-SYSTEM; do
		read -r st sz < <(pr $n "$T/c0"); head -c $((sz*512)) /dev/urandom | dd of="$CHR" bs=1M oflag=seek_bytes seek=$((st*512)) conv=notrunc status=none
	done
	mke2fs -F -q -t ext4 -L STATE -E offset=$STATE_OFF "$CHR" $((STATE_BYTES/4096))
	local l; l="$(losetup -f --show -o $STATE_OFF --sizelimit $STATE_BYTES "$CHR")"
	mkdir -p "$T/m"; mount "$l" "$T/m"
	for i in $(seq 1 20); do mkdir "$T/m/d$i"; head -c 20M /dev/urandom > "$T/m/d$i/f"; done	# spread over the block groups
	(cd "$T/m" && find . -type f | sort | xargs sha256sum) > "$T/state.sha"
	umount "$T/m"; losetup -d "$l"
	sfdisk -d "$CHR" > "$T/c0.dump"
	for n in KERN-A ROOT-A KERN-B ROOT-B OEM MINIOS-A MINIOS-B POWERWASH-DATA EFI-SYSTEM; do
		read -r st sz < <(pr $n "$T/c0"); echo "$n $(range_hash $st $sz)"
	done > "$T/c0.hashes"
}
state_ok() {	# <size in bytes of STATE now>: file system clean and every file as before
	local l; l="$(losetup -f --show -o $STATE_OFF --sizelimit $1 "$CHR")"
	e2fsck -fn "$l" > "$T/fsck" 2>&1 || { losetup -d "$l"; cat "$T/fsck"; return 1; }
	local r=0
	mount -o ro "$l" "$T/m"; (cd "$T/m" && sha256sum -c --quiet "$T/state.sha") || r=1
	umount "$T/m"; losetup -d "$l"; return $r
}

echo "== 5. --plan changes nothing; the install keeps ChromeOS (every partition, STATE's files) and appends ours"
make_chromeos
cp "$SRC" "$T/src5.raw"; SRC5="$T/src5.raw"
STATE_GIB=3 MAINT_GIB=1 run --beside-chromeos --plan "$SRC5" "$CHR" || { cat "$T/out"; fail "--plan failed"; }
grep -q "plan only" "$T/out" || fail "--plan did not say it stopped"
sfdisk -d "$CHR" | cmp -s - "$T/c0.dump" || fail "--plan changed the partition table"
STATE_GIB=3 MAINT_GIB=1 run --beside-chromeos "$SRC5" "$CHR" || { cat "$T/out"; fail "install beside ChromeOS failed"; }
tab "$CHR" > "$T/t5"
# ChromeOS's own entries, exactly (STATE only smaller)
diff <(sfdisk -d "$CHR" | norm | awk '!/name="STATE"/' | head -12) <(norm < "$T/c0.dump" | awk '!/name="STATE"/') > /dev/null || {
	lost="$(norm < "$T/c0.dump" | awk '!/name="STATE"/' | grep -vFx -f <(sfdisk -d "$CHR" | norm) || true)"; [ -z "$lost" ] || fail "a ChromeOS partition entry changed: $lost"; }
[ "$(pr STATE "$T/t5" | awk '{print $1}')" = $((200*MIB)) ] || fail "STATE moved"
[ "$(pr STATE "$T/t5" | awk '{print $2}')" = $((3*1024*MIB)) ] || fail "STATE is not 3 GiB"
[ "$(awk '$4=="KERN-A"' "$T/t5" | wc -l)" = 1 ] && [ "$(awk '$4=="OEM"' "$T/t5" | wc -l)" = 1 ] && [ "$(awk '$4=="RWFW-A"' "$T/t5" | wc -l)" = 0 ] || fail "our KERN-A/OEM/RWFW-A were not left out"
[ "$(awk '$4=="EFI-SYSTEM"' "$T/t5" | wc -l)" = 1 ] && [ "$(awk '$4=="GB-ESP"' "$T/t5" | wc -l)" = 1 ] || fail "EFI partition names are wrong"
for n in boot_a userdata GBMAINT GBRUNCH super; do [ "$(awk -v n=$n '$4==n' "$T/t5" | wc -l)" = 1 ] || fail "$n missing"; done
[ "$(awk '$4=="boot_a"{print $1}' "$T/t5")" -gt 12 ] || fail "boot_a did not get a number after ChromeOS's"
BA=$(awk '$4=="boot_a"{print $1}' "$T/t5")
ud_end=$(awk '$4=="userdata"{print $2+$3}' "$T/t5"); mt=$(awk '$4=="GBMAINT"{print $2}' "$T/t5"); mi=$(awk '$4=="MINIOS-B"{print $2}' "$T/t5")
[ "$ud_end" -le "$mt" ] && [ $((mt + 1024*MIB)) -le "$mi" ] || fail "userdata/GBMAINT do not fit before MINIOS-B"
st_end=$(( $(pr STATE "$T/t5" | awk '{print $1+$2}') ))
for n in GB-ESP super GBRUNCH GBVENDOR GBLOG boot_a userdata GBMAINT; do [ "$(pr $n "$T/t5" | awk '{print $1}')" -ge "$st_end" ] || fail "$n overlaps STATE"; done
# no two partitions overlap
awk '{print $2, $2+$3, $4}' "$T/t5" | sort -n | awk 'NR>1 && $1 < pe {print "overlap: " $3 " and " pn; bad=1} {pe=$2; pn=$3} END{exit bad}' || fail "partitions overlap"
# everything of ChromeOS's still byte for byte (all but STATE)
while read -r n h; do read -r st sz < <(pr $n "$T/t5"); [ "$(range_hash $st $sz)" = "$h" ] || fail "contents of $n changed"; done < "$T/c0.hashes"
state_ok $((3*1024*1024*1024)) || fail "STATE's file system or files are not as before"
mcopy -i "$CHR@@$(( $(pr GB-ESP "$T/t5" | awk '{print $1}') * 512 ))" ::/EFI/GBRUNCH/install.cfg - | grep -a "^set gb_bootpart=gpt$BA\$" > /dev/null || fail "install.cfg lacks gb_bootpart=gpt$BA"
mcopy -i "$CHR@@$(( $(pr GB-ESP "$T/t5" | awk '{print $1}') * 512 ))" ::/EFI/GBRUNCH/chromeos-table.sfdisk - | cmp -s - "$T/c0.dump" || fail "the old table is not saved on the new EFI partition"
mcopy -i "$SRC5@@$((1*MIB*512))" ::/EFI/GBRUNCH/chromeos-table.sfdisk - | cmp -s - "$T/c0.dump" || fail "the old table is not saved on the source"
echo "   ok: ChromeOS entries and contents unchanged, STATE 3 GiB with its files, boot_a is $BA, old table saved twice"

echo "== 6. --update beside ChromeOS keeps userdata and the saved table"
off=$(( $(pr userdata "$T/t5" | awk '{print $1}') / MIB + 20 ))
echo "PRECIOUS" | dd of="$CHR" bs=1M seek=$off conv=notrunc status=none
cp "$SRC" "$T/src6.raw"
run --update "$T/src6.raw" "$CHR" || { cat "$T/out"; fail "--update beside ChromeOS failed"; }
dd if="$CHR" bs=1M skip=$off count=1 status=none | grep -a PRECIOUS > /dev/null || fail "user data was lost in the update"
mcopy -i "$CHR@@$(( $(pr GB-ESP "$T/t5" | awk '{print $1}') * 512 ))" ::/EFI/GBRUNCH/chromeos-table.sfdisk - | cmp -s - "$T/c0.dump" || fail "the update lost the saved ChromeOS table"
tab "$CHR" | cmp -s - "$T/t5" || fail "the update changed the partition table"
state_ok $((3*1024*1024*1024)) || fail "STATE damaged by the update"
echo "   ok"

echo "== 6b. going back: the saved table restores ChromeOS's layout and STATE grows back to fill it"
cp --sparse=always "$CHR" "$T/restore.raw"
mcopy -i "$T/restore.raw@@$(( $(pr GB-ESP "$T/t5" | awk '{print $1}') * 512 ))" ::/EFI/GBRUNCH/chromeos-table.sfdisk "$T/restore.sfdisk"
sfdisk -q "$T/restore.raw" < "$T/restore.sfdisk" > /dev/null 2>&1 || fail "sfdisk could not restore the saved table"
[ "$(sfdisk -d "$T/restore.raw" | norm)" = "$(norm < "$T/c0.dump")" ] || fail "the restored table is not ChromeOS's original"
l="$(losetup -f --show -o $STATE_OFF --sizelimit $STATE_BYTES "$T/restore.raw")"
e2fsck -fn "$l" > /dev/null 2>&1 || { losetup -d "$l"; fail "STATE does not check clean after restoring the table"; }
resize2fs "$l" > /dev/null 2>&1 || { losetup -d "$l"; fail "STATE did not grow back"; }
e2fsck -fn "$l" > /dev/null 2>&1 || { losetup -d "$l"; fail "STATE does not check clean after growing"; }
mount -o ro "$l" "$T/m"; r=0; (cd "$T/m" && sha256sum -c --quiet "$T/state.sha") || r=1; umount "$T/m"; losetup -d "$l"; rm -f "$T/restore.raw"
[ $r = 0 ] || fail "STATE's files differ after going back"
echo "   ok: original table back, STATE 4 GiB again, files intact"

echo "== 7. refusals write nothing"
make_chromeos
before="$(sfdisk -d "$CHR")"
STATE_GIB=2 run --beside-chromeos "$SRC5" "$CHR" && fail "accepted a STATE_GIB the files do not fit in"
grep -q "nothing was written" "$T/out" || { cat "$T/out"; fail "no 'nothing was written' in the refusal"; }
[ "$(sfdisk -d "$CHR")" = "$before" ] || fail "the refused install changed the table"
sfdisk --delete "$CHR" 3 2>/dev/null; run --beside-chromeos "$SRC5" "$CHR" && fail "accepted a disk without ChromeOS's ROOT-A"
make_chromeos; STATE_GIB=3 run --beside-chromeos "$SRC5" "$CHR" || fail "setup of the second-install check failed"
run --beside-chromeos "$SRC5" "$CHR" && fail "accepted a second install on top of the first"
truncate -s 0 "$DST"; truncate -s 4G "$DST"; MAINT_GIB=0 run "$SRC" "$DST" || fail "classic setup failed"
run --beside-chromeos "$SRC5" "$DST" && fail "accepted a disk that is not a ChromeOS disk"
run --update --beside-chromeos "$SRC5" "$DST" && fail "accepted --update with --beside-chromeos"
echo "   ok: five refusals"

echo "== 8. not enough room: refused before anything is written"
make_chromeos; before="$(sfdisk -d "$CHR")"
STATE_GIB=3 MAINT_GIB=5 MIN_DATA_GIB=0 run --beside-chromeos "$SRC5" "$CHR" && fail "accepted a GBMAINT that does not fit"
MIN_DATA_GIB=5 STATE_GIB=3 run --beside-chromeos "$SRC5" "$CHR" && fail "accepted a userdata smaller than MIN_DATA_GIB"
grep -q "not enough room" "$T/out" || { cat "$T/out"; fail "no 'not enough room' in the refusal"; }
[ "$(sfdisk -d "$CHR")" = "$before" ] || fail "a refused install changed the table"
echo "   ok"
echo "ALL PASSED"
