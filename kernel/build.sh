#!/bin/bash
# Build the patched Googlebook kernel (run inside Linux/WSL).
#   kernel/build.sh <kernel tree> <out dir> <shipped .config> [make targets...]
# Method follows fukayatti/gbos-x86-port (kernel/kmake.sh): plain make with LLVM, the
# shipped config, a release string identical to the shipped kernel, and stable
# gendwarfksyms so symbol CRCs match Google's prebuilt modules.
set -euo pipefail
K="${1:?kernel tree}"; O="${2:?out dir}"; CFG="${3:?shipped config}"; shift 3
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../scripts/pins.sh"     # GOOGLE_KERNEL_RELEASE, e.g. 6.18.21-android17-5-g3938c8d97142-ab16302624
RELEASE_SUFFIX="${RELEASE_SUFFIX:--${GOOGLE_KERNEL_RELEASE#*-}}"     # everything after "6.18.21"
JOBS="${JOBS:-$(nproc)}"

[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
export KBUILD_GENDWARFKSYMS_STABLE=1
export LOCALVERSION=
export KBUILD_BUILD_USER=gb KBUILD_BUILD_HOST=gb KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 2026" KBUILD_BUILD_VERSION=1
# KERNEL_LLVM: the LLVM= make argument. Rust needs rustc and clang on the same LLVM major version for parts of the
# shipped configuration (RUST_INLINE_HELPERS); rustc 1.91.1 uses LLVM 21, so where the default clang is newer
# (Ubuntu 26.10 has clang 22), install clang-21/lld-21/llvm-21 and set KERNEL_LLVM=-21.
MAKE=(make -C "$K" O="$O" ARCH=x86_64 LLVM="${KERNEL_LLVM:-1}")
# arm64 build host (e.g. an Apple Silicon VM): host tools such as objtool and resolve_btfids include the system's
# arm64 asm/ headers, which use __u128, alongside the tree's older tools/include/uapi/linux/types.h that lacks it.
# Only programs that run on the build host are affected; the x86 kernel and its modules are unchanged.
[ "$(uname -m)" = aarch64 ] && MAKE+=(HOSTCFLAGS="-D__u128=__uint128_t -D__s128=__int128_t")
if command -v rustc >/dev/null; then
	MAKE+=(RUSTC="$(command -v rustc)" BINDGEN="$(command -v bindgen)"
	       RUST_LIB_SRC="$(rustc --print sysroot)/lib/rustlib/src/rust/library")
fi

mkdir -p "$O"
if [ ! -f "$O/.config" ] || [ "${RECONFIG:-0}" = 1 ]; then
	cp "$CFG" "$O/.config"
	"$K/scripts/config" --file "$O/.config" \
		--set-str LOCALVERSION "$RELEASE_SUFFIX" --disable LOCALVERSION_AUTO \
		--enable X86_ISA_EMU --enable MODULE_SIG_PROTECT_PREBUILT
	# optional extra fragments (drivers for a specific machine), merged in order
	for frag in ${CONFIG_FRAGMENTS:-}; do
		"$K/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$frag" >/dev/null
	done
	"${MAKE[@]}" olddefconfig
	python3 "$HERE/config_diff.py" "$CFG" "$O/.config" | tee "$O/config-delta.txt"
fi
# Kconfig drops options whose dependencies fail without a word, and a dropped option stays dropped in the reused
# .config. Losing CONFIG_RUST takes the Rust ashmem driver with it: no /dev/ashmem, and every app that shares a
# bitmap crashes (Google's setup wizard first). Stop instead of building such a kernel.
for opt in RUST ASHMEM; do
	if grep -q "^CONFIG_$opt=y" "$CFG" && ! grep -q "^CONFIG_$opt=y" "$O/.config"; then
		echo "CONFIG_$opt is set in the shipped configuration but not in $O/.config."
		echo "Check the Rust toolchain (make rustavailable; rustc 1.91.1, bindgen 0.72.1, see KERNEL_LLVM above),"
		echo "then rebuild with RECONFIG=1."
		exit 1
	fi
done
# CONFIG_UNUSED_KSYMS_WHITELIST="abi_symbollist.raw": Kleaf generates this from the KMI symbol
# lists. Reproduce it: every symbol name from gki/x86_64/symbols/*, one per line, sorted.
awk '!/^[[:space:]]*(\[|#|$)/ { gsub(/[[:space:]]/, ""); print }' "$K"/gki/x86_64/symbols/* | sort -u > "$O/abi_symbollist.raw.new"
cmp -s "$O/abi_symbollist.raw.new" "$O/abi_symbollist.raw" 2>/dev/null || mv "$O/abi_symbollist.raw.new" "$O/abi_symbollist.raw"
rm -f "$O/abi_symbollist.raw.new"

# CONFIG_MODULE_SIG_PROTECT_LIST="protected_module_names_list": build-tree paths (no .ko) of the GKI
# modules. Kleaf derives it from its GKI module list; here it is derived from the module file names
# shipped in system_dlkm (gki_modules.txt) and this build's modules.order, which only exists after
# the compile stage, hence the possible second make pass.
gen_protected() {
	python3 - "$O" "${GKI_MODULES_LIST:-$HERE/gki_modules.txt}" <<'PY'
import pathlib, sys
out, lst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
want = {l.strip().removesuffix(".ko") for l in lst.read_text().split() if l.strip()}
order = out / "modules.order"
paths = [l.strip().removesuffix(".o").removesuffix(".ko") for l in order.read_text().split()] if order.exists() else []
keep = sorted(p for p in paths if p.rsplit("/", 1)[-1] in want)
new = "".join(p + "\n" for p in keep)
f = out / "protected_module_names_list"
if not f.exists() or f.read_text() != new:
    f.write_text(new)
    print(f"protected_module_names_list: {len(keep)} of {len(want)} GKI modules mapped")
PY
}
if [ $# -eq 0 ]; then set -- bzImage modules; fi
gen_protected
before="$(sha256sum < "$O/protected_module_names_list")"
"${MAKE[@]}" -j"$JOBS" "$@"
gen_protected
if [ "$before" != "$(sha256sum < "$O/protected_module_names_list")" ]; then
	"${MAKE[@]}" -j"$JOBS" "$@"
fi
"${MAKE[@]}" -s kernelrelease
