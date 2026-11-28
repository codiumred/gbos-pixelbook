#!/bin/bash
# Build the Acer Chromebook Plus 515 (CB515-2H, board OMNIGUL, Raptor Lake-P) variant of the gbrunch image.
# Run inside Linux/WSL, as root (patch_oem.sh loop-mounts the compatibility partition).
#
#   image/build_omnigul_image.sh <inputs dir> <work dir> <kernel tree> <kernel out dir> <shipped config>
#
# Same structure as build_eve_image.sh (read that first) and the same kernel: Google's 6.18.21-android17-5 rebuilt
# with i915 and the ISA emulator. This CPU has GFNI, AVX-VNNI, SHA-NI and VAES; it lacks only AVX-IFMA (a handful of
# sites in Rust binaries, libinput among them), so the emulator stays but should rarely run. What differs from EVE
# (docs/omnigul.md has the hardware list):
#   - GPU firmware for Alder Lake-P graphics (8086:a7a9): adlp_dmc, adlp_guc_70, tgl_huc
#   - Wi-Fi/Bluetooth firmware for the AX211 (CNVi) and its Bluetooth (8087:0033)
#   - audio is SOF, and Google's vendor_dlkm already has every driver (snd-sof-pci-intel-tgl, sof_rt5682,
#     rt5682s, rt1015p); only the DSP firmware and topology are added, from the owner's ChromeOS
#   - its own audio HAL routing (audio/sof_omnigul: same card name as Google's Lenovo, different PCM numbers)
#   - no Pixelbook pieces: no AVS module or options, no pbmixer, no baseline zlib, no EVE key layout, no
#     DPCD backlight option
#   - no internal installer yet: the disk is NVMe, not eMMC, and the installer initramfs copies the build host's
#     own binaries, which are not x86 on an arm64 build host
# Output: <work dir>/omnigul.raw (a regular file; this script never writes to a device).
# The result contains Google-derived partitions: local use only, do not publish it.
set -euo pipefail
IN="${1:?inputs dir}"; W="${2:?work dir}"; K="${3:?kernel tree}"; O="${4:?kernel out dir}"; CFG="${5:?shipped config}"
IMG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HERE="$(cd "$IMG/.." && pwd)"
IN="$(cd "$IN" && pwd)"
export GBRUNCH_TOOLS="$IN/gbrunch/tools"	# for lp_offset.py
B="$W/omnigul"
LF="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain"
FW="adlp_dmc.bin adlp_guc_70.bin tgl_huc.bin"
MODS="intel-gtt.ko i2c-algo-bit.ko wmi.ko video.ko drm_buddy.ko drm_display_helper.ko i915.ko"

[ -f "$W/native.raw" ] || { echo "run gbrunch_assemble.sh first"; exit 1; }
mkdir -p "$B/fw/i915"

fetch() {	# <linux-firmware path> <output>: a real file, not the few bytes the web view serves for a symlink
	[ -s "$2" ] || curl -sSfL --retry 3 -o "$2" "$LF/$1"
	LC_ALL=C grep -qa '[^[:print:][:space:]]' "$2" || { echo "$1: plain text, not a firmware file"; rm -f "$2"; exit 1; }
}

# 1. GPU firmware (redistributable Intel blobs from linux-firmware; not kept in this repository)
for f in $FW; do fetch "i915/$f" "$B/fw/i915/$f"; done
(cd "$B/fw" && sha256sum i915/*) | tee "$B/firmware.sha256"

# 2. the kernel (shared with EVE: same tree, configuration and output directory)
CONFIG_FRAGMENTS="$HERE/kernel/eve.config" bash "$HERE/kernel/build.sh" "$K" "$O" "$CFG" > "$B/kernel_build.log" 2>&1 \
	|| { tail -n 30 "$B/kernel_build.log"; exit 1; }
rm -rf "$B/staging"
CONFIG_FRAGMENTS="$HERE/kernel/eve.config" bash "$HERE/kernel/build.sh" "$K" "$O" "$CFG" \
	INSTALL_MOD_PATH="$B/staging" INSTALL_MOD_STRIP=1 modules_install > "$B/modules_install.log" 2>&1
REL="$(ls "$B/staging/lib/modules")"

# 3. initrd = gbrunch initrd + overlay (later cpio members replace earlier ones): i915 and its dependencies with the
#    GPU firmware in the first stage, as on EVE. NVMe, the block layer and the USB storage path are built into
#    Google's kernel, so no storage module is needed here.
python3 - "$W" "$B" "$REL" "$MODS" "$FW" <<'PY'
import gzip, pathlib, sys
W, B, rel, mods, fws = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4].split(), sys.argv[5].split()
stage = B / "staging/lib/modules" / rel

def entry(name, data, mode, ino):
    n = name.encode() + bytes(1)
    h = b"070701" + b"".join(f"{v:08x}".encode() for v in (ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(n), 0)) + n
    h += bytes(-len(h) % 4) + data
    return h + bytes(-len(h) % 4)

found = {p.name: p for p in stage.rglob("*.ko")}
dep = {}
for line in (stage / "modules.dep").read_text().splitlines():
    k, _, v = line.partition(":")
    dep[k.rsplit("/", 1)[-1]] = [d.rsplit("/", 1)[-1] for d in v.split()]
files, ino = [], 980000
for m in mods:
    files.append((f"lib/modules/{m}", found[m].read_bytes(), 0o100644))
deps = "".join(f"/lib/modules/{m}:" + "".join(f" /lib/modules/{d}" for d in dep.get(m, [])) + "\n" for m in mods)
load = "".join(m + "\n" for m in mods)
alias = "".join(l + "\n" for l in (stage / "modules.alias").read_text().splitlines()
                if l.split()[-1] in {m[:-3].replace("-", "_") for m in mods})
for name, text in (("modules.load", load), ("modules.load.recovery", load), ("modules.dep", deps),
                   ("modules.alias", alias), ("modules.softdep", "\n"), ("modules.options", "\n")):
    files.append((f"lib/modules/{name}", text.encode(), 0o100644))
for f in fws:
    files.append((f"lib/firmware/i915/{f}", (B / "fw/i915" / f).read_bytes(), 0o100644))
# first-stage fstab = gbrunch's, with a gentler /metadata mount (see build_eve_image.sh)
fst = (W / "kit/assets/fstab.android-desktop").read_text()
fst = fst.replace("noatime,nosuid,nodev,discard,data=journal,commit=1", "noatime,nosuid,nodev,commit=30")
files.append(("first_stage_ramdisk/fstab.android-desktop", fst.encode(), 0o100644))
overlay = b""
for name, data, mode in files:
    overlay += entry(name, data, mode, ino); ino += 1
overlay += entry("TRAILER!!!", b"", 0, ino)
base = gzip.decompress((W / "gbrunch-initrd.gz").read_bytes())
(W / "omnigul-initrd.gz").write_bytes(gzip.compress(base + overlay, 6, mtime=0))
print("initrd:", (W / "omnigul-initrd.gz").stat().st_size, "bytes; first-stage modules:", " ".join(mods))
PY

# 4. kernel command line: gbrunch's, minus the PC serial console and boot_part_uuid (set by the menu at boot, see
#    build_eve_image.sh), plus: the Cr50 TPM kept away from Google's userland as on EVE (ChromeOS owns it),
#    isa_emu=profile so the kernel log shows whether anything still traps, and the audio DSP given to SOF.
#    Google's vendor_dlkm has both Intel DSP drivers; on the first boot ueventd loaded snd-soc-avs first, which bound
#    the DSP (8086:51ca) and failed on intel/avs/adl/dsp_basefw.bin, leaving no sound card. ChromeOS runs this board
#    on SOF: snd_intel_dspcfg.dsp_driver=3 selects it and snd_soc_avs is not loaded at all (the reverse of EVE's
#    dsp_driver=4).
BASE="$(sed -E 's/ ?console=ttyS0,115200//; s/ ?earlycon=[^ ]+//; s/ ?androidboot\.boot_part_uuid=[^ ]+//' "$W/gbrunch-cmdline.txt")"
UUID0="$(grep -o 'androidboot\.boot_part_uuid=[^ ]*' "$W/gbrunch-cmdline.txt" | cut -d= -f2)"
BL="tpm,tpm_tis_core,tpm_tis,tpm_tis_spi,tpm_tis_i2c_cr50,cros_ec_debugfs,snd_soc_avs"
COMMON="$BASE intel_iommu=igfx_off firmware_class.path=/vendor/firmware isa_emu=profile snd_intel_dspcfg.dsp_driver=3"
DEV="$COMMON module_blacklist=$BL"
# safe mode keeps the audio DSP driver from loading at all (module_blacklist is one list: the last one given wins)
SAFE="$COMMON module_blacklist=$BL,snd_sof_pci_intel_tgl"
echo "$DEV" > "$W/omnigul-cmdline.txt"
SUSPENDDBG="no_console_suspend pm_debug_messages"
CRASH="panic=10 panic_on_oops=1 softlockup_panic=1 hardlockup_panic=1 nmi_watchdog=1 watchdog_thresh=5 rcupdate.rcu_cpu_stall_timeout=10 sysctl.kernel.panic_on_rcu_stall=1 hung_task_panic=1 hung_task_timeout_secs=60"
# 3b. internal-install initramfs (install/): GRUB's "Install to the internal disk" entry boots our kernel with it. The tools
#     inside must be x86-64. On an x86 build host the host's own are used; on any other host (the arm64 VM) an x86 sysroot
#     is unpacked first (install/make_x86_sysroot.sh, needs the amd64 architecture in apt). NVMe and USB storage are
#     built into the kernel, so no modules are added. GB_MAINT_GIB (default 8) is the space reserved at the end of the
#     disk for the maintenance/update system; 0 reserves nothing.
GB_MAINT_GIB="${GB_MAINT_GIB:-8}"
# GB_STATE_GIB: with the "beside ChromeOS" install, the size ChromeOS's own data partition is shrunk to (its files are kept
#     if they fit with 2 GiB to spare; the installer refuses otherwise).
GB_STATE_GIB="${GB_STATE_GIB:-32}"
if [ "$(uname -m)" = x86_64 ] && [ -z "${X86_SYSROOT:-}" ]; then
	bash "$HERE/install/build_installer_initramfs.sh" "$B/installer.gz"
else
	XS="${X86_SYSROOT:-$W/x86sysroot}"
	[ -d "$XS/usr" ] || bash "$HERE/install/make_x86_sysroot.sh" "$XS"
	SYSROOT="$XS" bash "$HERE/install/build_installer_initramfs.sh" "$B/installer.gz"
fi

cat > "$B/grub.cfg" <<EOF
set timeout=${GB_MENU_TIMEOUT:-30}
set default=0
insmod regexp
insmod probe
insmod smbios
# The disk this menu was loaded from (see build_eve_image.sh): Android's first stage uses the disk whose boot_a
# partition (GPT entry 13) has the UUID passed as androidboot.boot_part_uuid.
regexp --set=1:gb_disk '^[(]?([^,()]+),' "\$root"
set gb_bootpart=gpt13
set gb_data=ram
# result of the last run of the internal installer started from this USB stick
if [ -f /EFI/GBRUNCH/install-result.txt ]; then
 cat /EFI/GBRUNCH/install-result.txt
 echo
 echo 'The menu follows in 15 seconds (any key: now).'
 sleep --interruptible 15
fi
# an install on the internal disk writes install.cfg: gb_data=disk, and gb_bootpart when boot_a is not partition 13 (next to ChromeOS)
if [ -f /EFI/GBRUNCH/install.cfg ]; then source /EFI/GBRUNCH/install.cfg; fi
probe --set=gb_boot_uuid --part-uuid "(\$gb_disk,\$gb_bootpart)"
if [ -z "\$gb_boot_uuid" ]; then set gb_boot_uuid=$UUID0; fi
export gb_boot_uuid
export gb_data
smbios --type=1 --get-string=4 --set=system_vendor
# The menu of an internal install (gb_data=disk) is for the person using the laptop: just Googlebook OS. Safe mode, the debug
# and test options and the firmware settings are shown on the USB stick's menu (and in QEMU, whose boot test needs the debug entry).
set gb_show_dev=0
if [ "\$gb_data" = ram -o "\$system_vendor" = QEMU ]; then set gb_show_dev=1; fi
if [ "\$system_vendor" = "QEMU" ]; then
 serial --unit=0 --speed=115200
 terminal_output console serial
 set default="debug>qemu"
fi
menuentry 'Googlebook OS' {
 echo 'Starting. The screen stays black until Android draws (about a minute).'
 linux /EFI/GBRUNCH/kernel $DEV androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data androidboot.gbsuspend=1 mem_sleep_default=s2idle
 initrd /EFI/GBRUNCH/initrd.gz
}
if [ "\$gb_show_dev" = 1 ]; then
menuentry 'Googlebook OS, safe mode: internal audio off' {
 linux /EFI/GBRUNCH/kernel $SAFE androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data androidboot.gbaudio=0
 initrd /EFI/GBRUNCH/initrd.gz
}
if [ "\$gb_data" = ram ]; then
menuentry 'Check the internal disk first (changes nothing; shows what the install would do)' {
 echo 'This only reads the internal disk: it checks ChromeOS'"'"'s data partition and shows the plan.'
 echo 'The result appears here the next time this menu starts (about a minute).'
 linux /EFI/GBRUNCH/kernel rdinit=/init androidboot.boot_part_uuid=\$gb_boot_uuid gb_install=plan gb_state_gib=$GB_STATE_GIB gb_maint_gib=$GB_MAINT_GIB loglevel=3
 initrd /EFI/GBRUNCH/installer.gz
 boot
}
menuentry 'Install to the internal disk, keeping ChromeOS (only if the check passes; not possible on LVM ChromeOS)' {
 echo 'This installs Googlebook OS on the internal NVMe disk next to ChromeOS. ChromeOS stays and'
 echo 'keeps working: its data partition is made smaller (its files are kept, up to $GB_STATE_GIB GB),'
 echo 'and Googlebook OS gets the space that frees up. The old partition table is saved on this USB stick.'
 echo 'You need a ChromeOS recovery USB stick only if something goes wrong. Shut ChromeOS down normally first.'
 echo
 echo 'The install takes about 10 to 25 minutes and the screen does not change while it runs.'
 echo 'Keep the charger connected. When it is done the laptop turns itself off:'
 echo 'then remove the USB stick and turn it on; the boot menu offers both systems.'
 echo 'If it restarts instead, the next start of this USB stick shows what went wrong.'
 echo
 echo -n 'Type INSTALL and press Enter to start, or press Enter to go back: '
 read gb_answer
 if [ "\$gb_answer" = INSTALL ]; then
  echo
  echo 'Installing. Do not turn the laptop off.'
  linux /EFI/GBRUNCH/kernel rdinit=/init androidboot.boot_part_uuid=\$gb_boot_uuid gb_install=beside gb_state_gib=$GB_STATE_GIB gb_maint_gib=$GB_MAINT_GIB loglevel=3
  initrd /EFI/GBRUNCH/installer.gz
  boot
 fi
}
menuentry 'Install to the internal disk (erases ChromeOS and everything on it)' {
 echo 'This copies Googlebook OS from this USB stick to the internal NVMe disk.'
 echo 'EVERYTHING on the internal disk is erased, including ChromeOS and its data.'
 echo 'To go back to ChromeOS later you need a ChromeOS recovery USB stick.'
 echo 'App data then lives on the internal disk and survives restarts.'
 echo
 echo 'The install takes about 10 to 25 minutes and the screen does not change while it runs.'
 echo 'Keep the charger connected. When it is done the laptop turns itself off:'
 echo 'then remove the USB stick and turn it on; Googlebook OS is on the boot menu (the alternate bootloader).'
 echo 'If it restarts instead, the next start of this USB stick shows what went wrong.'
 echo
 echo -n 'Type ERASE and press Enter to start, or press Enter to go back: '
 read gb_answer
 if [ "\$gb_answer" = ERASE ]; then
  echo
  echo 'Installing. Do not turn the laptop off.'
  linux /EFI/GBRUNCH/kernel rdinit=/init androidboot.boot_part_uuid=\$gb_boot_uuid gb_maint_gib=$GB_MAINT_GIB loglevel=3
  initrd /EFI/GBRUNCH/installer.gz
  boot
 fi
}
menuentry 'Update the internal disk from this USB stick (keeps apps and data)' {
 echo 'This replaces the system on the internal disk with the one on this USB stick.'
 echo 'Apps, accounts, settings and files on the internal disk are kept.'
 echo 'It only works on an internal install made by this installer (same system partitions).'
 echo
 echo 'It takes about 10 minutes and the screen does not change while it runs.'
 echo 'Keep the charger connected. When it is done the laptop turns itself off.'
 echo
 echo -n 'Type UPDATE and press Enter to start, or press Enter to go back: '
 read gb_answer
 if [ "\$gb_answer" = UPDATE ]; then
  echo
  echo 'Updating. Do not turn the laptop off.'
  linux /EFI/GBRUNCH/kernel rdinit=/init androidboot.boot_part_uuid=\$gb_boot_uuid gb_install=update loglevel=3
  initrd /EFI/GBRUNCH/installer.gz
  boot
 fi
}
fi
fi
if [ "\$gb_show_dev" = 1 ]; then
submenu 'Debug and test options' --id debug {
 menuentry 'Crash capture (reboots itself after a freeze and keeps the kernel log)' {
  echo 'If it freezes it should reboot within a minute. If not, press Refresh+Power (not a long power press).'
  linux /EFI/GBRUNCH/kernel $DEV androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data $CRASH gblog=full
  initrd /EFI/GBRUNCH/initrd.gz
 }
 menuentry 'Suspend test: allow sleep on lid close, s2idle' {
  echo 'Lid close suspends the machine. If it does not wake up on lid open or a key press,'
  echo 'press Refresh+Power, then copy the logs: the kernel log of the failed resume is kept.'
  linux /EFI/GBRUNCH/kernel $DEV androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data androidboot.gbsuspend=1 mem_sleep_default=s2idle $SUSPENDDBG $CRASH gblog=full
  initrd /EFI/GBRUNCH/initrd.gz
 }
 menuentry 'Full diagnostics logging (60 log snapshots over 30 minutes instead of 10)' {
  linux /EFI/GBRUNCH/kernel $DEV androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data gblog=full
  initrd /EFI/GBRUNCH/initrd.gz
 }
 menuentry 'Serial console and emulation profiling (QEMU)' --id qemu {
  linux /EFI/GBRUNCH/kernel $DEV androidboot.boot_part_uuid=\$gb_boot_uuid androidboot.gbdata=\$gb_data console=ttyS0,115200 earlycon=uart8250,io,0x3f8,115200 isa_emu=profile
  initrd /EFI/GBRUNCH/initrd.gz
 }
}
menuentry 'UEFI firmware settings' { fwsetup }
fi
EOF
grub-script-check "$B/grub.cfg" || { echo "grub.cfg has a syntax error"; exit 1; }
GRUB_MODS="part_gpt part_msdos fat normal configfile echo test regexp probe smbios search search_fs_uuid search_fs_file
	search_label linux efi_gop all_video gfxterm font terminal serial efifwsetup reboot halt ls cat sleep read"
grub-mkimage -O x86_64-efi -p /EFI/GBRUNCH -o "$B/BOOTX64.EFI" $GRUB_MODS

# 5. image: copy of gbrunch's, with the boot files replaced on the EFI partition
rm -f "$W/omnigul.raw"
cp --sparse=always "$W/native.raw" "$W/omnigul.raw.part" && mv "$W/omnigul.raw.part" "$W/omnigul.raw"

# 6. board firmware that Google's vendor partition lacks. gbrunch points firmware_class.path at /oem/firmware, so
#    patch_oem.sh copies everything under $B/vfw there. Entries are <path the kernel requests>|<linux-firmware path>.
VFWSRC="iwlwifi-so-a0-gf-a0-89.ucode|intel/iwlwifi/iwlwifi-so-a0-gf-a0-89.ucode
	iwlwifi-so-a0-gf-a0.pnvm|intel/iwlwifi/iwlwifi-so-a0-gf-a0.pnvm
	intel/ibt-0040-0041.sfi|intel/ibt-0040-0041.sfi
	intel/ibt-0040-0041.ddc|intel/ibt-0040-0041.ddc"
ARGS=(); VFW=""
rm -rf "$B/vfw"
for e in $VFWSRC; do
	f="${e%%|*}"; src="${e#*|}"; VFW="$VFW $f"
	mkdir -p "$(dirname "$B/vfw/$f")" "$(dirname "$B/fwcache/$f")"
	fetch "$src" "$B/fwcache/$f"
	cp "$B/fwcache/$f" "$B/vfw/$f"
	ARGS+=("firmware/$f=$B/vfw/$f")
done
(cd "$B/vfw" && sha256sum $VFW) | tee "$B/vendor-firmware.sha256"

# 6b. audio DSP firmware and topology, from the owner's own ChromeOS install (copied off the laptop into
#     inputs/chromeos-omnigul; never published), as for EVE's AVS firmware. ChromeOS loads
#     intel/sof/community/sof-rpl.ri and intel/sof-tplg/sof-rpl-rt1019-rt5682.tplg (IPC3); the whole two directories
#     are taken so symlinked names resolve. Without them the image builds and boots without internal audio.
SOFSRC="$IN/chromeos-omnigul/lib/firmware/intel"
if [ -f "$SOFSRC/sof-tplg/sof-rpl-rt1019-rt5682.tplg" ]; then
	for d in sof sof-tplg; do
		mkdir -p "$B/vfw/intel/$d"
		cp -rL "$SOFSRC/$d/." "$B/vfw/intel/$d/"
	done
	(cd "$B/vfw" && find intel/sof intel/sof-tplg -type f | sort | xargs sha256sum) > "$B/sof-firmware.sha256"
	wc -l < "$B/sof-firmware.sha256" | xargs echo "SOF firmware files:"
else
	echo "NOTE: $SOFSRC/sof-tplg/sof-rpl-rt1019-rt5682.tplg missing: the image will have no audio firmware"
fi

CFGLBL="u:object_r:vendor_configs_file:s0"
mkdir -p "$B/vcfg"
extract_vendor() {	# <path in vendor> <output file>, read from the GBVENDOR partition of the image being built
	local off
	off="$(sfdisk -d "$W/omnigul.raw" | awk -F'[=, ]+' '/name="GBVENDOR"/ {for(i=1;i<=NF;i++) if($i=="start") print $(i+1)*512}')"
	[ -n "$off" ] || { echo "GBVENDOR not found"; return 1; }
	dump.erofs --offset="$off" --cat --path="$1" "$W/omnigul.raw" > "$2"
}

# 6c. audio HAL configuration. Google's audio_default.xml already names a card "sof-rt5682" (the Lenovo's), so dras
#     would pick the Lenovo's routing, whose PCM numbers differ from this board's (speaker and headset swapped, HDMI
#     offset). The replacement points the same card name at audio/sof_omnigul; the volume curves stay Google's.
#     The files are also placed at dras's fixed fallback paths, as on EVE (see build_eve_image.sh).
extract_vendor /etc/audio/sof-rt5682_alc5682ivs_tas2563/volume_curves.xml "$B/vcfg/volume_curves.xml"
ARGS+=("etc/data/hal_configs/audio_default.xml=$HERE/audio/audio_default.omnigul.xml:$CFGLBL"
	"etc/audio/sof_omnigul/audio_config.xml=$HERE/audio/sof_omnigul/audio_config.xml:$CFGLBL"
	"etc/audio/sof_omnigul/mixer_paths.xml=$HERE/audio/sof_omnigul/mixer_paths.xml:$CFGLBL"
	"etc/audio/sof_omnigul/volume_curves.xml=$B/vcfg/volume_curves.xml:$CFGLBL"
	"etc/audio_config.xml=$HERE/audio/sof_omnigul/audio_config.xml:$CFGLBL"
	"etc/mixer_paths.xml=$HERE/audio/sof_omnigul/mixer_paths.xml:$CFGLBL"
	"etc/volume_curves.xml=$B/vcfg/volume_curves.xml:$CFGLBL")

# 6d. SELinux: the same rules as EVE (policy/rules.txt) on top of gbrunch's derived vendor policy
TOOL="$B/extend-vendor-policy"
[ -x "$TOOL" ] || bash "$HERE/policy/build_policy_tool.sh" "$TOOL" "$IN/gbrunch"
extract_vendor /etc/selinux/precompiled_sepolicy "$B/vcfg/precompiled_sepolicy.in"
RULES=()
while read -r s t c p _; do
	case "$s" in ''|'#'*) continue ;; esac
	RULES+=("$s" "$t" "$c" "$p")
done < "$HERE/policy/rules.txt"
"$TOOL" "$B/vcfg/precompiled_sepolicy.in" "$B/vcfg/precompiled_sepolicy" "${RULES[@]}" | tee "$B/policy-changes.txt"
ARGS+=("etc/selinux/precompiled_sepolicy=$B/vcfg/precompiled_sepolicy:$CFGLBL")
python3 "$IMG/vendor_overlay.py" "$W/omnigul.raw" "$B/vendor" "${ARGS[@]}"

# 7. a roomy /data (see build_eve_image.sh)
python3 "$IMG/grow_userdata.py" "$W/omnigul.raw" --gib "${USERDATA_GIB:-8}"

# 8. compatibility partition: no AICore model copy, /data in RAM (EVE_DATA=ram, default) or on disk, logger with
#    this board's touchpad in its input trace. The only overlay file is the audio safe-mode placeholder, which
#    androidboot.gbaudio=0 bind-mounts over /vendor/etc/audio_config.xml (patch_oem.sh), as on EVE.
rm -rf "$B/oemfiles"; mkdir -p "$B/oemfiles/vendor/etc"
install -m 0644 "$HERE/audio/audio_config.off.xml" "$B/oemfiles/vendor/etc/audio_config.xml"
LOG_TOUCHPAD="06CB:91D5" EVE_FW_DIR="$B/vfw" EVE_OVERLAY_DIR="$B/oemfiles" bash "$IMG/patch_oem.sh" "$W/omnigul.raw" "${EVE_DATA:-ram}"
OFF="$(sfdisk -d "$W/omnigul.raw" | awk -F'[=, ]+' '/type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B/ {for(i=1;i<=NF;i++) if($i=="start") print $(i+1)*512}')"
[ -n "$OFF" ] || { echo "EFI system partition not found"; exit 1; }
mcopy -o -i "$W/omnigul.raw@@$OFF" "$O/arch/x86/boot/bzImage" ::/EFI/GBRUNCH/kernel
mcopy -o -i "$W/omnigul.raw@@$OFF" "$W/omnigul-initrd.gz" ::/EFI/GBRUNCH/initrd.gz
mcopy -o -i "$W/omnigul.raw@@$OFF" "$B/grub.cfg" ::/EFI/GBRUNCH/grub.cfg
mcopy -o -i "$W/omnigul.raw@@$OFF" "$B/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
mcopy -o -i "$W/omnigul.raw@@$OFF" "$B/installer.gz" ::/EFI/GBRUNCH/installer.gz
# Pristine copies of the two runtime partitions that are not all zeros (an empty ext4 /metadata and an empty FAT log
# partition, ~100 KB compressed), taken from the freshly assembled image: install/install_to_disk.sh writes these instead
# of whatever state a used USB stick has accumulated.
mkdir -p "$B/pristine"
for p in metadata GBLOG; do
	read -r ps pz < <(sfdisk -d "$W/native.raw" | sed -nE "s/.*start= *([0-9]+), size= *([0-9]+),.*name=\"$p\".*/\1 \2/p")
	dd if="$W/native.raw" bs=512 skip="$ps" count="$pz" status=none | gzip -9n > "$B/pristine/$p.img.gz"
done
mmd -D s -i "$W/omnigul.raw@@$OFF" ::/EFI/GBRUNCH/pristine 2>/dev/null || true
mcopy -o -i "$W/omnigul.raw@@$OFF" "$B/pristine/metadata.img.gz" "$B/pristine/GBLOG.img.gz" ::/EFI/GBRUNCH/pristine/
mdir -i "$W/omnigul.raw@@$OFF" ::/EFI/GBRUNCH | sed -n 4,12p
ls -la "$W/omnigul.raw"
sha256sum "$O/arch/x86/boot/bzImage" "$W/omnigul-initrd.gz" | sed "s#$W/##; s#$O/##" | tee "$B/boot-files.sha256"
