#!/bin/bash
# Build the installer initramfs that GRUB's "Install to the internal disk" entry boots with our kernel: a minimal
# Linux userland (busybox for mount/mdev/power, and bash, util-linux, e2fsprogs, mtools and GNU coreutils with their
# libraries) plus install_to_disk.sh and, when given, the storage-controller modules. Run inside Linux/WSL.
#   install/build_installer_initramfs.sh <output .gz> [<directory with cqhci.ko sdhci-uhs2.ko sdhci-pci.ko>]
# Without a module directory no module is added (the Omnigul's NVMe and USB drivers are built into the kernel).
#
# SYSROOT=<directory from install/make_x86_sysroot.sh>: take the programs from there instead of from the build machine.
# Needed whenever the build machine is not x86-64 (the Omnigul build runs on an arm64 VM); without it the plain version
# copies the machine's own programs, which is only right when the machine is the target's architecture.
set -euo pipefail
OUT="${1:?output initramfs}"; GM="${2:-}"
SYSROOT="${SYSROOT:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R="$(mktemp -d)"; trap 'rm -rf "$R"' EXIT
mkdir -p "$R"/{bin,dev,proc,sys,tmp,etc,modules,installer}
# the kernel opens /dev/console for init before anything is mounted (needs root to create)
mknod -m 600 "$R/dev/console" c 5 1
mknod -m 666 "$R/dev/null" c 1 3

if [ -n "$SYSROOT" ]; then
	[ -d "$SYSROOT" ] || { echo "SYSROOT $SYSROOT is not a directory"; exit 1; }
	# --- programs and libraries from an x86-64 sysroot, found with readelf so nothing has to run on this machine ---
	LIBDIRS="lib/x86_64-linux-gnu usr/lib/x86_64-linux-gnu lib64 usr/lib64 lib usr/lib"
	resolve() {	# <path inside the sysroot> -> the file on this machine, following symlinks inside the sysroot
		local p="$SYSROOT$1" t
		while [ -L "$p" ]; do t="$(readlink "$p")"; case "$t" in /*) p="$SYSROOT$t" ;; *) p="$(dirname "$p")/$t" ;; esac; done
		echo "$p"
	}
	find_tool() {	# <name> -> path inside the sysroot
		local d
		for d in usr/bin bin usr/sbin sbin; do [ -e "$SYSROOT/$d/$1" ] && { echo "/$d/$1"; return 0; }; done
		return 1
	}
	declare -A SEEN=()
	add_lib() {	# <soname>
		local so="$1" d f
		[ -n "${SEEN[$so]:-}" ] && return 0
		SEEN[$so]=1
		for d in $LIBDIRS; do
			[ -e "$SYSROOT/$d/$so" ] || continue
			f="$(resolve "/$d/$so")"
			mkdir -p "$R/lib/x86_64-linux-gnu"
			cp -L "$f" "$R/lib/x86_64-linux-gnu/$so"
			add_needed "$f"
			return 0
		done
		echo "library $so not found in $SYSROOT" >&2; return 1
	}
	add_needed() {	# <elf file on this machine>
		local so
		for so in $(readelf -d "$1" 2>/dev/null | sed -nE 's/.*\(NEEDED\).*\[([^]]+)\].*/\1/p'); do add_lib "$so"; done
	}
	copy_tool() {	# <name in the sysroot> <name in /bin>
		local p f interp
		p="$(find_tool "$1")" || { echo "missing $1 in $SYSROOT"; exit 1; }
		f="$(resolve "$p")"
		cp -L "$f" "$R/bin/$2"
		add_needed "$f"
		interp="$(readelf -l "$f" 2>/dev/null | sed -nE 's/.*Requesting program interpreter: ([^]]+)\].*/\1/p')"
		if [ -n "$interp" ] && [ ! -e "$R$interp" ]; then
			mkdir -p "$R$(dirname "$interp")"
			cp -L "$(resolve "$interp")" "$R$interp" 2>/dev/null || cp -L "$(resolve "/lib/x86_64-linux-gnu/$(basename "$interp")")" "$R$interp"
		fi
	}
	BB="$(find_tool busybox-static || find_tool busybox)" || { echo "no busybox in $SYSROOT"; exit 1; }
	cp -L "$(resolve "$BB")" "$R/bin/busybox"
	file -L "$R/bin/busybox" | grep -q "statically linked" || { echo "the sysroot's busybox is not static"; exit 1; }
	for a in sh mount umount mdev insmod poweroff reboot sleep mkdir ls mknod; do ln -s busybox "$R/bin/$a"; done
	for t in bash sfdisk wipefs lsblk blkid mke2fs tune2fs e2fsck resize2fs mcopy mmd blockdev; do copy_tool "$t" "$t"; done
	for t in dd sha256sum gzip readlink stat sort seq tr id date cmp cut sync awk sed grep rm cat wc head tail tee; do
		if find_tool "gnu$t" >/dev/null 2>&1; then copy_tool "gnu$t" "$t"
		elif [ "$t" = awk ] && find_tool gawk >/dev/null 2>&1; then copy_tool gawk awk
		else copy_tool "$t" "$t"; fi
	done
	[ -f "$SYSROOT/etc/mke2fs.conf" ] && cp "$SYSROOT/etc/mke2fs.conf" "$R/etc/"
	# mtools converts FAT file names through DOS codepage 850 with glibc's iconv, which needs these converter modules
	GCONV_REL=""
	for d in $LIBDIRS; do [ -e "$SYSROOT/$d/gconv/IBM850.so" ] && { GCONV_REL="$d/gconv"; break; }; done
	[ -n "$GCONV_REL" ] || { echo "glibc gconv IBM850 module not found in $SYSROOT"; exit 1; }
	# glibc looks for its converters in the directory it was configured with: /usr/lib/x86_64-linux-gnu/gconv on Debian and
	# Ubuntu (not /lib/..., even though the two are the same directory on a merged-usr system). Put them there for real and
	# make the other path a link, whichever one the sysroot listed first.
	GDEST="usr/lib/x86_64-linux-gnu/gconv"
	mkdir -p "$R/$GDEST" "$R/lib/x86_64-linux-gnu"
	cp "$SYSROOT/$GCONV_REL/IBM850.so" "$R/$GDEST/"
	for f in gconv-modules gconv-modules.cache; do [ -f "$SYSROOT/$GCONV_REL/$f" ] && cp "$SYSROOT/$GCONV_REL/$f" "$R/$GDEST/"; done
	[ -d "$SYSROOT/$GCONV_REL/gconv-modules.d" ] && cp -r "$SYSROOT/$GCONV_REL/gconv-modules.d" "$R/$GDEST/"
	ln -sfn ../../usr/lib/x86_64-linux-gnu/gconv "$R/lib/x86_64-linux-gnu/gconv"
else
	command -v busybox >/dev/null && file -L "$(command -v busybox)" | grep -q "statically linked" \
		|| { echo "needs a static busybox (apt install busybox-static)"; exit 1; }
	cp "$(command -v busybox)" "$R/bin/busybox"
	for a in sh mount umount mdev insmod poweroff reboot sleep mkdir ls mknod; do ln -s busybox "$R/bin/$a"; done
	copy_with_libs() {	# <binary path> <name in /bin>
		local real
		real="$(readlink -f "$1")"
		cp "$real" "$R/bin/$2"
		ldd "$real" 2>/dev/null | grep -oE '/[^ ]+\.so[^ ]*' | while read -r lib; do
			[ -e "$R$lib" ] || { mkdir -p "$R$(dirname "$lib")"; cp -L "$lib" "$R$lib"; }
		done
	}
	for t in bash sfdisk wipefs lsblk blkid mke2fs tune2fs e2fsck resize2fs mcopy mmd dd sha256sum gzip readlink stat sort seq tr id date \
		cmp cut sync awk sed grep blockdev rm cat wc head tail tee; do
		# Ubuntu 25.10+ ships the Rust coreutils, whose every tool is a copy of one 11 MB binary; prefer the GNU
		# versions (installed as gnu<name>) when present, they are about 100 KB each.
		p="$(command -v "gnu$t" || command -v "$t")" || { echo "missing $t"; exit 1; }
		copy_with_libs "$p" "$t"
	done
	[ -f /etc/mke2fs.conf ] && cp /etc/mke2fs.conf "$R/etc/"
	GCONV="$(dirname "$(find /usr/lib -name IBM850.so -path '*gconv*' | head -1)")"
	[ -n "$GCONV" ] && [ "$GCONV" != . ] || { echo "glibc gconv IBM850 module not found"; exit 1; }
	mkdir -p "$R$GCONV"
	cp "$GCONV/IBM850.so" "$R$GCONV/"
	for f in gconv-modules gconv-modules.cache; do [ -f "$GCONV/$f" ] && cp "$GCONV/$f" "$R$GCONV/"; done
	[ -d "$GCONV/gconv-modules.d" ] && cp -r "$GCONV/gconv-modules.d" "$R$GCONV/"
fi
if [ -n "$GM" ]; then
	for m in cqhci sdhci-uhs2 sdhci-pci; do cp "$GM/$m.ko" "$R/modules/"; done
fi
install -m 0755 "$HERE/initramfs-init.sh" "$R/init"
install -m 0755 "$HERE/install_to_disk.sh" "$R/installer/install_to_disk.sh"
(cd "$R" && find . | LC_ALL=C sort | cpio -o -H newc --quiet | gzip -9n) > "$OUT"
echo "installer initramfs: $(stat -c %s "$OUT") bytes, $(cd "$R" && find . -type f | wc -l) files"
