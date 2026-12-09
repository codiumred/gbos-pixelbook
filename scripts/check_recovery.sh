#!/bin/bash
# Does this repository work with a given Google recovery build? Run inside Linux/WSL.
#
#   scripts/check_recovery.sh [latest|<build number>] [--record-tested] [--cleanup]
#
#   latest           the newest build Google's catalog lists for the Lenovo "ruby" (default)
#   <build number>   a specific build, for example 16693588
#   --record-tested  also write the build and its hashes into scripts/pins.sh as the last TESTED build. Do this only after
#                    you built that image and tested it on a Pixelbook.
#   --cleanup        delete the downloaded files afterwards (for CI; they are 8 GB)
#
# You do not need this to build: ./build.sh takes the tested build by itself. This is for finding out whether a newer
# build will work, and for the weekly GitHub check (.github/workflows/check-recovery.yml).
#
# It downloads the recovery ZIP (the same files ./build.sh uses), checks it against the MD5 in Google's catalog, extracts the
# image and runs image/retarget_kit.py on it: is the kernel the one this repository builds, and are the modules the assembler
# copies all there and built for it? It also lists which of gbrunch's hard-coded constants differ for this image.
#
# Exit status: 0 usable, 2 not usable (the message says why; the usual reason is a new kernel), 1 error.
# "Usable" means the assembly inputs fit. It does not mean the build or the boot were tried.
# Needs: python3, curl, dump.erofs (erofs-utils 1.8.5 or newer), about 30 GB free.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IN="${INPUTS:-$HOME/googlebook-pixelbook/inputs}"
TARGET=latest; RECORD=0; CLEANUP=0
for a in "$@"; do
	case "$a" in
		--record-tested) RECORD=1 ;;
		--cleanup) CLEANUP=1 ;;
		latest|[0-9]*) TARGET="$a" ;;
		*) echo "unknown argument: $a"; sed -n 2,12p "$0"; exit 1 ;;
	esac
done
[ "$RECORD" = 1 ] && [ "$CLEANUP" = 1 ] && { echo "--record-tested and --cleanup do not go together (the ZIP hash is taken from the ZIP)"; exit 1; }
. "$ROOT/scripts/pins.sh"
RECOVERY_BUILD="$TARGET"
. "$ROOT/scripts/resolve_recovery.sh"     # RECOVERY_BUILD, RECOVERY_ID, RECOVERY_URL, RECOVERY_ZIP_MD5
say() { printf '\n== %s\n' "$*"; }
mkdir -p "$IN/recovery"; IN="$(cd "$IN" && pwd)"

say "which build"
echo "checking: $RECOVERY_ID"
echo "last tested on a Pixelbook: $TESTED_BUILD"
ZIP="$IN/recovery/ruby-recovery-$RECOVERY_BUILD.zip"; RAW="$IN/recovery/ruby-recovery-$RECOVERY_BUILD.raw"
if [ ! -e "$RAW" ]; then
	say "download"
	if [ ! -e "$ZIP" ]; then
		curl -fL --retry 3 -C - $([ -t 2 ] || echo --no-progress-meter) -o "$ZIP.part" "$RECOVERY_URL"
		mv "$ZIP.part" "$ZIP"
	fi
	if [ -n "$RECOVERY_ZIP_MD5" ]; then
		[ "$(md5sum < "$ZIP" | cut -d' ' -f1)" = "$RECOVERY_ZIP_MD5" ] || { rm -f "$ZIP"; echo "MD5 of the ZIP does not match Google's catalog ($RECOVERY_ZIP_MD5). Deleted it; run again."; exit 1; }
		echo "ZIP matches the MD5 in Google's catalog"
	else
		echo "note: no MD5 from Google's catalog for this build, so the ZIP was not checked against one"
	fi
	say "extract"
	python3 "$ROOT/tools/extract_recovery_raw.py" "$ZIP" "$RAW.part"
	mv "$RAW.part" "$RAW"
fi
RAW_SHA="$(sha256sum < "$RAW" | cut -d' ' -f1)"
ZIP_SHA=""; [ -e "$ZIP" ] && ZIP_SHA="$(sha256sum < "$ZIP" | cut -d' ' -f1)"
if [ "$CLEANUP" = 1 ]; then rm -f "$ZIP"; fi	# the ZIP is no longer needed, and CI has little disk
echo "raw image SHA-256: $RAW_SHA"

say "check against what this repository builds"
GB="$IN/gbrunch"
mkdir -p "$GB/dist"
cp -p "$ROOT/third_party/gbrunch/dist/gbrunch-compatibility-assets-v7.tar.gz" "$GB/dist/"
KIT_TGZ="$GB/dist/gbrunch-compatibility-assets-v7.tar.gz"
[ "$(sha256sum < "$KIT_TGZ" | cut -d' ' -f1)" = "$GBRUNCH_KIT_SHA" ] || { echo "gbrunch kit does not match the pinned hash"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
tar -xzf "$KIT_TGZ" -C "$TMP" --strip-components=1
set +e
python3 "$ROOT/image/retarget_kit.py" "$RAW" "$TMP/assets" --check --kernel-release "$GOOGLE_KERNEL_RELEASE" \
	${REPORT:+--report "$REPORT"}
RC=$?
set -e
if [ "$CLEANUP" = 1 ]; then rm -f "$RAW" "$RAW.part"; fi
if [ "$RC" -ne 0 ]; then
	echo
	if [ "$RC" = 2 ]; then
		echo "Build $RECOVERY_BUILD cannot be used by this repository as it is."
	else
		echo "Build $RECOVERY_BUILD could not be checked (see the error above)."
	fi
	exit "$RC"
fi
echo
echo "Build $RECOVERY_BUILD fits. (That is not a test: the build and the boot were not tried.)"

if [ "$RECORD" = 1 ]; then
	say "record as the tested build"
	P="$ROOT/scripts/pins.sh"; OLD_BUILD="$TESTED_BUILD"; OLD_RAW="$TESTED_RAW_SHA"
	DATE=""; if [ "$RECOVERY_BUILD" = "$LATEST_BUILD" ]; then DATE="$LATEST_DATE"; fi
	sed -i -E \
		-e "s|^TESTED_BUILD=.*|TESTED_BUILD=$RECOVERY_BUILD|" \
		-e "s|^TESTED_ZIP_SHA=.*|TESTED_ZIP_SHA=$ZIP_SHA|" \
		-e "s|^TESTED_RAW_SHA=.*|TESTED_RAW_SHA=$RAW_SHA|" \
		-e "s|^#   build [0-9]+ = .*|#   build $RECOVERY_ID${DATE:+, catalog date $DATE}. Recorded by scripts/check_recovery.sh.|" \
		"$P"
	if [ "$RECOVERY_BUILD" != "$OLD_BUILD" ]; then
		sed -i -E "s|^#   Previous build: .*|#   Previous build: $OLD_BUILD, raw $OLD_RAW|" "$P"
	fi
	echo "scripts/pins.sh now records build $RECOVERY_BUILD as tested. Look at it with 'git diff'."
fi
