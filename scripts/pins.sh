# Versions of the Google software this build starts from. Sourced by scripts/fetch_inputs.sh, scripts/check_recovery.sh
# and kernel/build.sh.
#
# Google's recovery image (Lenovo "ruby") is NOT pinned. Google's setup makes you update when it sees an old build, so an
# old pin only gets in the way. By default ./build.sh uses the newest build Google's catalog lists
# (scripts/resolve_recovery.sh). It checks the download against the MD5 in the catalog, and image/retarget_kit.py checks
# that the image still fits what this repository builds (the kernel, and the modules the assembler copies).
#
#   RECOVERY_BUILD=latest      (default) the newest build in Google's catalog
#   RECOVERY_BUILD=16658739    a specific build; the tested one below is also checked against its hashes
#
# TESTED_*: the last build that was tested on a Pixelbook. It is the fallback when the catalog cannot be read, and its
# hashes are enforced when it is the one chosen. Record a newer one with scripts/check_recovery.sh <build> --record-tested
# after you tested it on the device.
#   build 16658739 = CL3B.260622.276.R4, Android 17, SDK 37.1, security patch 2026-10-01, built 2026-10-20.
#   Previous build: 16452207 = CL3B.260622.271.R1, raw 4f4490415d4db0721fa99ad10abd64b1b05c284b6c0e413907da948561de8c9e
TESTED_BUILD=16658739
TESTED_ZIP_SHA=
TESTED_RAW_SHA=805de2e7251b2ec0c2089af0fe8f0547c386a58e8c5e24614d506697456837db

# ChromeOS recovery image for the Pixelbook ("eve"), used only by scripts/extract_chromeos_firmware.sh to get the audio DSP
# firmware (/lib/firmware/intel/avs) when you cannot copy it from a running Pixelbook.
#   ChromeOS 16700.68.0 (LTS channel). Builds before about 16000 (for example the 15886 "stable" one) still use the old
#   dsp_fw_kbl audio driver and have no intel/avs directory. Google's list of recovery images:
#   https://dl.google.com/dl/edgedl/chromeos/recovery/recovery2.json
#   EVE_AVS_SHA is the SHA-256 of the sorted per-file hashes of the extracted tree (the pin that matters; it was checked
#   against the files copied by hand from a real Pixelbook).
EVE_RECOVERY_URL=https://dl.google.com/dl/edgedl/chromeos/recovery/chromeos_16700.68.0_eve_recovery_lts-channel_EveMPKeys-v11.bin.zip
EVE_RECOVERY_ZIP_SHA=4e9329391eb625ee365ee1f8cf00fe916ae37467bf02116d0b1a8a6fdfdbb3d8
EVE_AVS_SHA=4f595c6ca39f1c85d93406608c994cd8ec3da72f3d68fea878f70cabee3698ef

# The kernel Google ships in the recovery, and the source this repository builds it from. The assembler step compares
# the kernel in the recovery with GOOGLE_KERNEL_RELEASE (image/retarget_kit.py): a build with a different kernel needs
# new kernel source and a new patch set, so the build stops before the long part instead of failing in it. This is the one
# Google-side pin that stays: it is the source code this repository compiles.
#   KERNEL_TAG / KERNEL_COMMIT_PREFIX: the AOSP kernel/common tag, and the "g..." part of the release string.
#   kernel/build.sh builds with exactly this release string, so that Google's prebuilt modules load.
GOOGLE_KERNEL_RELEASE=6.18.21-android17-5-g3938c8d97142-ab16302624
KERNEL_TAG=android17-6.18-2026-06_r52
KERNEL_COMMIT_PREFIX=3938c8d97142

# gbrunch (compatibility kit, assembler, policy tool). The three files this build actually uses are vendored in
# third_party/gbrunch/ (see its README) rather than cloned live: upstream went quiet 2026-10-12 and is a single-
# author, single-device project, so depending on it staying reachable was the wrong trade. GBRUNCH_URL/_COMMIT
# below are kept only as provenance and for the weekly check-recovery.yml job, which clones the live repo just to
# watch whether it ever moves again.
GBRUNCH_URL="${GBRUNCH_URL:-https://github.com/danbyumagic/gbrunch.git}"
GBRUNCH_COMMIT=4523889706b598d4f8c7380cb74bbac68ef3ac4e
GBRUNCH_KIT_SHA=ba6eac2e2c1482bb3b0e4f4c1aee658b1dc488cce54e5ccbb2726e01fa3376c3
