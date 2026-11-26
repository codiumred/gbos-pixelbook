#!/bin/bash
# Fast logic test of install/install_to_disk.sh on a tiny made-up Googlebook image and files as disks (about 10 seconds, no
# root needed beyond what sfdisk/mke2fs need on files, no QEMU). Checks: a fresh install with a reserved GBMAINT partition
# gets the right table (userdata ends before GBMAINT, GBMAINT is last, boot_a is still number 13), an --update keeps
# userdata and ignores GBMAINT, and an --update on a table that really differs is refused. The real boot-time test is
# qemu/qemu_installer_test.sh.
#   install/test_layout.sh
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
start=$((93*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x6"
start=$((94*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x7"
start=$((95*MIB)),  size=$((1*MIB)),  type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="x8"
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
run() { INSTALL_ALLOW_FILE_TARGET=1 INSTALL_LOG="$T/log" MIN_DATA_GIB=0 bash "$HERE/install_to_disk.sh" --yes "$@" > "$T/out" 2>&1; }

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
echo "ALL PASSED"
