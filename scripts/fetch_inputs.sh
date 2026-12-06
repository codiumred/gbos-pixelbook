#!/bin/bash
# Download (or reuse) everything the build needs that this repository does not contain, and verify each item
# against a pinned hash. Run inside Linux/WSL. Nothing here is redistributed: each user fetches Google's and
# AOSP's files from their official hosts.
#
#   scripts/fetch_inputs.sh [inputs dir]        (default: $INPUTS, else ~/googlebook-pixelbook/inputs)
#
# Result:
#   <inputs>/gbrunch/                     gbrunch's compatibility kit, assembler and policy tool, copied from the
#                                         vendored files in third_party/gbrunch/ (see its README), not cloned live
#   <inputs>/recovery/ruby-recovery.raw   Google's Lenovo "ruby" Googlebook recovery (the newest build, or RECOVERY_BUILD; 19 GB, sparse; a link to ruby-recovery-<build>.raw)
#   <inputs>/donor/super.raw              AOSP Cuttlefish build 16373615 super partition (baseline zlib source)
#   <inputs>/kernel/common/               AOSP kernel/common at the commit of the shipped 6.18.21-android17-5 kernel
#   <inputs>/chromeos/lib/firmware/intel/avs/   Pixelbook audio DSP firmware (scripts/extract_chromeos_firmware.sh; see the note at the end)
#
# SKIP_DONOR=1 leaves out the Cuttlefish donor (only a baseline zlib for CPUs without AVX-VNNI).
# Already present files are reused after their hash is checked; a hash that does not match stops the script.
# Downloads: about 7.8 GB (recovery ZIP) + 1.2 GB (donor ZIP) + 0.3 GB (kernel source). Needs ~45 GB free.
set -euo pipefail
IN="${1:-${INPUTS:-$HOME/googlebook-pixelbook/inputs}}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$IN"; IN="$(cd "$IN" && pwd)"

. "$ROOT/scripts/pins.sh"     # tested build, kernel, gbrunch and ChromeOS pins

DONOR_URL="https://ci.android.com/builds/submitted/16373615/aosp_cf_x86_64_only_phone-userdebug/latest/raw/aosp_cf_x86_64_only_phone-img-16373615.zip"
DONOR_ZIP_BYTES=1163638742
DONOR_ZIP_SHA=601d55e3197a2a612becc6931f111fd00caac5cbc70e0fa8261fbdb4cb22c695

KERNEL_URL=https://android.googlesource.com/kernel/common     # KERNEL_TAG and KERNEL_COMMIT_PREFIX: scripts/pins.sh

say() { printf '\n== %s\n' "$*"; }
# sha256 of a big file, remembered in <file>.sha256ok next to it (keyed by size and mtime) so reruns are fast
checked() {	# <file> <expected sha256>
	local f="$1" want="$2" stamp="$1.sha256ok" key
	key="$(stat -L -c '%s %Y' "$f") $want"
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ]; then return 0; fi
	echo "verifying $(basename "$f") ..."
	[ "$(sha256sum < "$f" | cut -d' ' -f1)" = "$want" ] || { echo "SHA-256 mismatch: $f"; return 1; }
	echo "$key" > "$stamp"
}

say "gbrunch $GBRUNCH_COMMIT (vendored, see third_party/gbrunch/README.md)"
mkdir -p "$IN/gbrunch/dist" "$IN/gbrunch/tools"
cp -p "$ROOT/third_party/gbrunch/dist/gbrunch-compatibility-assets-v7.tar.gz" "$IN/gbrunch/dist/"
cp -p "$ROOT/third_party/gbrunch/tools/extend_vendor_policy.c" "$ROOT/third_party/gbrunch/tools/inspect_recovery.py" "$IN/gbrunch/tools/"
checked "$IN/gbrunch/dist/gbrunch-compatibility-assets-v7.tar.gz" "$GBRUNCH_KIT_SHA"

say "Googlebook recovery (ruby)"
. "$ROOT/scripts/resolve_recovery.sh"     # RECOVERY_BUILD (the newest by default), URL, catalog MD5; pinned hashes for the tested build
echo "build: $RECOVERY_ID"
mkdir -p "$IN/recovery"
LINK="$IN/recovery/ruby-recovery.raw"     # what image/gbrunch_assemble.sh reads: a link to the chosen build's file
RAW="$IN/recovery/ruby-recovery-$RECOVERY_BUILD.raw"
ZIP="$IN/recovery/ruby-recovery-$RECOVERY_BUILD.zip"
# An image from an earlier version of these scripts is a plain file. Give it its build's name when it is the tested build.
if [ -f "$LINK" ] && [ ! -L "$LINK" ]; then
	if [ "$(sha256sum < "$LINK" | cut -d' ' -f1)" = "$TESTED_RAW_SHA" ]; then
		mv "$LINK" "$IN/recovery/ruby-recovery-$TESTED_BUILD.raw"
		[ -e "$IN/recovery/ruby-recovery.zip" ] && mv "$IN/recovery/ruby-recovery.zip" "$IN/recovery/ruby-recovery-$TESTED_BUILD.zip"
	else
		mv "$LINK" "$LINK.unknown"; echo "kept an image of unknown build as $LINK.unknown"
	fi
	rm -f "$LINK.sha256ok" "$IN/recovery/ruby-recovery.zip.sha256ok"
fi
if [ ! -e "$RAW" ]; then
	if [ ! -e "$ZIP" ]; then
		curl -fL --retry 3 -C - -o "$ZIP.part" "$RECOVERY_URL"
		mv "$ZIP.part" "$ZIP"
	fi
	if [ -n "$RECOVERY_ZIP_MD5" ]; then
		[ "$(md5sum < "$ZIP" | cut -d' ' -f1)" = "$RECOVERY_ZIP_MD5" ] \
			|| { rm -f "$ZIP"; echo "MD5 of the downloaded ZIP does not match Google's catalog ($RECOVERY_ZIP_MD5). Deleted it; run again."; exit 1; }
		echo "ZIP matches the MD5 in Google's catalog"
	else
		echo "note: no MD5 from Google's catalog for build $RECOVERY_BUILD (not listed, or the catalog could not be read), so the ZIP is not checked against one"
	fi
	if [ -n "$RECOVERY_ZIP_SHA" ]; then checked "$ZIP" "$RECOVERY_ZIP_SHA"; fi
	echo "extracting the raw image (sparse) ..."
	python3 "$ROOT/tools/extract_recovery_raw.py" "$ZIP" "$RAW.part"
	mv "$RAW.part" "$RAW"
fi
if [ -n "$RECOVERY_RAW_SHA" ]; then
	checked "$RAW" "$RECOVERY_RAW_SHA"
else
	echo "note: build $RECOVERY_BUILD is not the tested build ($TESTED_BUILD), so it has no pinned hash; the build checks that it fits (image/retarget_kit.py)"
fi
ln -sfn "$(basename "$RAW")" "$LINK"

say "AOSP Cuttlefish donor (16373615)"
if [ "${SKIP_DONOR:-0}" = 1 ]; then
	echo "skipped (SKIP_DONOR=1): libz stays Google's; the baseline zlib is only needed on CPUs without AVX-VNNI"
else
mkdir -p "$IN/donor"
if [ ! -e "$IN/donor/super.raw" ]; then
	DZ="$IN/donor/aosp_cf_img-16373615.zip"
	if [ ! -e "$DZ" ]; then
		# ci.android.com redirects to a signed storage.googleapis.com URL; fetch in ranged chunks so a dropped
		# connection costs 64 MB, not the whole file. -f makes an HTTP error (404/403) fail instead of being
		# saved as an HTML "chunk" and reported as a mysterious size mismatch.
		: > "$DZ.part"; s=0; C=67108864
		while [ $s -lt $DONOR_ZIP_BYTES ]; do
			e=$((s + C - 1)); [ $e -ge $DONOR_ZIP_BYTES ] && e=$((DONOR_ZIP_BYTES - 1))
			for try in 1 2 3 4 5; do
				curl -fsSL -r $s-$e -o "$IN/donor/chunk.tmp" "$DONOR_URL" && [ "$(stat -c %s "$IN/donor/chunk.tmp")" -eq $((e - s + 1)) ] && break
				sleep 3
			done
			[ "$(stat -c %s "$IN/donor/chunk.tmp")" -eq $((e - s + 1)) ] || { echo "donor download failed at byte $s (URL: $DONOR_URL). Check 'curl -I' on that URL; if it is gone, download the ZIP by hand to $DZ and rerun."; exit 1; }
			cat "$IN/donor/chunk.tmp" >> "$DZ.part"; s=$((e + 1))
		done
		rm -f "$IN/donor/chunk.tmp"; mv "$DZ.part" "$DZ"
	fi
	checked "$DZ" "$DONOR_ZIP_SHA"
	python3 - "$DZ" "$IN/donor/super.img" <<'PY'
import shutil, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z, z.open("super.img") as f, open(sys.argv[2], "wb") as out:
    shutil.copyfileobj(f, out, 1 << 20)
PY
	python3 "$ROOT/tools/unsparse.py" "$IN/donor/super.img" "$IN/donor/super.raw.part"
	mv "$IN/donor/super.raw.part" "$IN/donor/super.raw"; rm -f "$IN/donor/super.img"
fi
[ -s "$IN/donor/super.raw" ]
fi

say "kernel/common $KERNEL_TAG"
if [ "${ALLOW_LOCAL_KERNEL_TREE:-0}" = 1 ] && [ -d "$IN/kernel/common" ]; then
	echo "using the existing tree at $IN/kernel/common without checking its commit (ALLOW_LOCAL_KERNEL_TREE=1)"
elif [ ! -d "$IN/kernel/common/.git" ]; then
	mkdir -p "$IN/kernel"
	git init -q "$IN/kernel/common"
	git -C "$IN/kernel/common" fetch -q --depth 1 "$KERNEL_URL" "refs/tags/$KERNEL_TAG"
	git -C "$IN/kernel/common" -c advice.detachedHead=false checkout -q FETCH_HEAD
fi
if [ "${ALLOW_LOCAL_KERNEL_TREE:-0}" != 1 ]; then
	case "$(git -C "$IN/kernel/common" rev-parse 'HEAD^{commit}')" in
		"$KERNEL_COMMIT_PREFIX"*) ;;
		*) echo "kernel tree is not at $KERNEL_COMMIT_PREFIX"; exit 1 ;;
	esac
fi

say "Pixelbook audio firmware"
if [ -d "$IN/chromeos/lib/firmware/intel/avs" ]; then
	(cd "$IN/chromeos/lib/firmware" && find intel/avs -type f -o -type l | sort | wc -l | xargs echo "files:")
else
	cat <<EOF
MISSING: $IN/chromeos/lib/firmware/intel/avs
The audio DSP firmware and topologies for this board are not in linux-firmware in the form ChromeOS uses.
Get them from ChromeOS itself, one of:
  - from Google's official Pixelbook (eve) ChromeOS recovery image, no Pixelbook needed:
      scripts/extract_chromeos_firmware.sh $IN
  - on a Pixelbook still running ChromeOS: copy /lib/firmware/intel/avs to a USB stick (see docs/BUILD.md)
Without them the image builds and boots, but has no internal audio.
EOF
fi
say "done: $IN"
