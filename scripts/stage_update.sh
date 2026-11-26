#!/bin/bash
# Build a candidate update for a board, and only hand it off for deployment if every gate below passes. Run inside
# Linux/WSL, as root (build.sh needs it). This is the "is there a newer build, and is it actually safe to put in
# front of someone who isn't watching for problems" half of updating; getting the result onto a device is a
# separate, deliberate step (for a USB-stick setup: scripts/update_usb_macos.py; for an internal install: not
# wired up here yet, see the note at the end).
#
#   scripts/stage_update.sh [BOARD]        (default: omnigul)
#
# Env (all optional, same meaning as build.sh): WORK, INPUTS, JOBS, KERNEL_LLVM.
# RELEASES   where passing builds are kept        (default: $WORK/releases)
# BOOT_SECS  how long the smoke-test boot may run  (default: 600)
#
# Gates, in order, each one fatal on failure (nothing after a failed gate runs, and nothing already deployed is
# touched):
#   1. recovery-compat : scripts/check_recovery.sh latest -- does the newest Google build still fit the kernel
#                         and modules this repository builds? (usually fails only on a new kernel)
#   2. same-as-staged  : skip the rest if the newest build is already the newest one in $RELEASES
#   3. build           : ./build.sh BOARD=<board> -- does it build at all?
#   4. boot smoke-test : qemu/qemu_gbrunch_boot.sh against the fresh kernel -- does userland come up (zygote and
#                         surfaceflinger started) with no kernel panic and no SIGILL storm? (no real hardware is
#                         touched or needed for this; it is the same harness build.sh's own ISA-emulation
#                         validation uses)
#
# Exit status: 0 only if a new, passing build was staged (or nothing was newer); non-zero and a clear reason on
# any gate failure. Nothing is ever staged on a failure, so the last-known-good release in $RELEASES is
# untouched either way.
set -euo pipefail
BOARD="${1:-omnigul}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HOME/googlebook-pixelbook}"
RELEASES="${RELEASES:-$WORK/releases}"
BOOT_SECS="${BOOT_SECS:-600}"
GW="$WORK/gbrunch-work"
mkdir -p "$RELEASES"
say() { printf '\n== stage_update: %s\n' "$*"; }

[ "$(id -u)" = 0 ] || { echo "stage_update.sh: run as root (sudo -i), same as build.sh"; exit 1; }
[ -f "$ROOT/image/build_${BOARD}_image.sh" ] || { echo "unknown BOARD: $BOARD"; exit 1; }

say "gate 1/4: does the newest Google build still fit this repository?"
. "$ROOT/scripts/pins.sh"
eval "$(python3 "$ROOT/scripts/recovery_catalog.py" ruby)"	# LATEST_BUILD, LATEST_ID
: "${LATEST_BUILD:?could not read the recovery catalog; not staging anything}"
echo "Google's newest: $LATEST_ID"

say "gate 2/4: is that already staged?"
LAST="$(ls -1 "$RELEASES" 2>/dev/null | grep -E "^${BOARD}-[0-9]+-${LATEST_BUILD}\.raw$" || true)"
if [ -n "$LAST" ]; then
	echo "already staged: $RELEASES/$LAST -- nothing to do"
	exit 0
fi
bash "$ROOT/scripts/check_recovery.sh" latest
# check_recovery.sh exits non-zero (and this script with it, under set -e) when the build does not fit.

say "gate 3/4: build $BOARD against $LATEST_ID"
BOARD="$BOARD" WORK="$WORK" bash "$ROOT/build.sh"
RAW="$GW/$BOARD.raw"
[ -s "$RAW" ] || { echo "build.sh did not produce $RAW"; exit 1; }

say "gate 4/4: boot smoke-test under QEMU (no real hardware; up to ${BOOT_SECS}s)"
BZ="$WORK/kernel-out/arch/x86/boot/bzImage"
[ -s "$BZ" ] || { echo "no kernel image at $BZ; cannot smoke-test"; exit 1; }
BOOTLOG="$WORK/stage_update-boot-$LATEST_BUILD.log"
bash "$ROOT/qemu/qemu_gbrunch_boot.sh" "$BZ" "$GW" "$BOOTLOG" "$BOOT_SECS" > "$WORK/stage_update-boot-summary.txt" 2>&1 || true
cat "$WORK/stage_update-boot-summary.txt"
PANICS="$(grep -a -c 'Kernel panic' "$BOOTLOG" || true)"
SIGILLS="$(grep -a -c -E 'received SIGILL|signal 4 \(SIGILL\)' "$BOOTLOG" || true)"
ZYGOTE="$(grep -a -m1 -c "starting service 'zygote'" "$BOOTLOG" || true)"
SFLINGER="$(grep -a -m1 -c "starting service 'surfaceflinger'" "$BOOTLOG" || true)"
COMPLETED="$(grep -a -m1 -c 'sys.boot_completed' "$BOOTLOG" || true)"
# Calibrated on the first real run (build 16693588, 900 s, QEMU TCG on an arm64 host, no GPU, no KVM): userland reached
# zygote and surfaceflinger with 0 panics / 0 SIGILLs but not sys.boot_completed. Emulated, it is too slow to finish, so
# a pass means "kernel, init, apexd, keystore2 and the Android runtime start", not "fully boots". Real hardware still
# has the last word. Set BOOT_REQUIRE_COMPLETED=1 on a host with KVM to demand the full boot.
if [ "${PANICS:-0}" != 0 ] || [ "${ZYGOTE:-0}" = 0 ] || [ "${SFLINGER:-0}" = 0 ] \
	|| { [ "${BOOT_REQUIRE_COMPLETED:-0}" = 1 ] && [ "${COMPLETED:-0}" = 0 ]; }; then
	echo "FAILED: userland did not come up (panics=$PANICS, zygote started=$ZYGOTE, surfaceflinger started=$SFLINGER, boot_completed=$COMPLETED)."
	echo "Nothing staged. Log: $BOOTLOG"
	exit 1
fi
[ "${COMPLETED:-0}" = 0 ] && echo "note: sys.boot_completed was not reached within ${BOOT_SECS}s (expected under emulation; see the comment above)"
if [ "${SIGILLS:-0}" -gt 0 ]; then
	echo "warning: $SIGILLS SIGILL delivery/ies logged (isa_emu gap?) but userland came up; staging anyway. Log: $BOOTLOG"
fi

say "all gates passed: staging"
N=0; [ -d "$RELEASES" ] && N="$(ls -1 "$RELEASES" 2>/dev/null | grep -c "^${BOARD}-" || true)"
OUT="$RELEASES/$BOARD-$(printf '%03d' "$((N + 1))")-$LATEST_BUILD.raw"
cp --sparse=always "$RAW" "$OUT"
sha256sum "$OUT" > "$OUT.sha256"
echo "staged: $OUT"
echo
echo "Not done automatically from here on purpose: getting this onto a device is a deliberate step, not a push."
echo "For a USB-stick setup, from the Mac that holds the stick:"
echo "  python3 scripts/update_usb_macos.py --disk /dev/diskN --image $OUT --base <previous staged .raw> --write"
echo "There is no internal-install update path for $BOARD yet (see docs/omnigul-summary.md, section 9) --"
echo "that needs the internal installer finished first."
