#!/bin/bash
# Unpack the x86-64 programs the installer needs (bash, util-linux, e2fsprogs, mtools, busybox, and their libraries) into a
# directory, on a machine of any architecture. install/build_installer_initramfs.sh uses it as SYSROOT, so the installer
# for an x86 laptop can be built on an arm64 host (the Omnigul build runs on an arm64 VM): the plain script copies the build
# machine's own programs, which would be arm64 there. Run on Debian/Ubuntu with the amd64 architecture added
# (dpkg --add-architecture amd64 && apt-get update); needs no root, only apt-get download and dpkg-deb.
#   install/make_x86_sysroot.sh <output directory>
set -euo pipefail
OUT="${1:?output directory}"
PKGS="busybox-static gnu-coreutils diffutils bash fdisk util-linux e2fsprogs mtools libc6 gzip sed gawk grep"
dpkg --print-foreign-architectures | grep -qx amd64 || { echo "add the amd64 architecture first: sudo dpkg --add-architecture amd64 && sudo apt-get update"; exit 1; }
D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
mkdir -p "$OUT"
# the packages plus everything they depend on (not recommends), for amd64 only
LIST="$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances \
	$(for p in $PKGS; do echo "$p:amd64"; done) 2>/dev/null | grep -E '^[a-z0-9]' | grep -v '^<' | sed 's/:any$//; s/:amd64$//' | sort -u)"
(cd "$D" && for p in $LIST; do apt-get download "$p:amd64" >/dev/null 2>&1 || apt-get download "$p" >/dev/null 2>&1 || echo "skipped $p" >&2; done)
n=0
for deb in "$D"/*.deb; do
	[ "$(dpkg-deb -f "$deb" Architecture)" = amd64 ] || [ "$(dpkg-deb -f "$deb" Architecture)" = all ] || continue
	dpkg-deb -x "$deb" "$OUT"; n=$((n + 1))
done
echo "x86 sysroot: $n packages unpacked into $OUT"
for f in bin/busybox usr/bin/bash bin/bash usr/sbin/sfdisk sbin/sfdisk usr/bin/mcopy usr/sbin/mke2fs sbin/mke2fs; do
	[ -e "$OUT/$f" ] && echo "  $f: $(file -b "$OUT/$f" | cut -c1-60)"
done
