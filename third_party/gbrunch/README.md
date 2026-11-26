# Vendored gbrunch files

This build used to `git clone` gbrunch (https://github.com/danbyumagic/gbrunch, MIT) at a pinned commit every
time. That upstream has had no commits in 45+ days, is a single-author project tested on one physical laptop,
and has distributed release ISOs from a temporary Filebin mirror — all signs it could disappear or go stale
without notice. Since this build only ever touched three files out of the whole checkout, those three are
vendored here instead of depending on the live repo being reachable.

Source: https://github.com/danbyumagic/gbrunch
Commit: 4523889706b598d4f8c7380cb74bbac68ef3ac4e (also recorded as GBRUNCH_COMMIT in scripts/pins.sh)
Vendored: 2026-11-26
License: MIT (LICENSE in this directory, copied unchanged from that commit)

Files, and why each one is here (grep the exact call sites in image/, policy/, scripts/ for `gbrunch` if this
ever needs re-deriving):
- `dist/gbrunch-compatibility-assets-v7.tar.gz` — the prebuilt compatibility kit (tool-VM image, assembler,
  software KeyMint/Gatekeeper) that `image/gbrunch_assemble.sh` extracts and runs. SHA-256 pinned as
  GBRUNCH_KIT_SHA in scripts/pins.sh; matches the vendored copy here.
- `tools/extend_vendor_policy.c` — compiled by `policy/build_policy_tool.sh` into the sepolicy-extension tool.
- `tools/inspect_recovery.py` — read by `image/lp_offset.py` (via the GBRUNCH_TOOLS directory) to parse liblp
  metadata.

Nothing else from gbrunch's checkout is used by this build (confirmed by grepping every reference to
`$IN/gbrunch` and `GBRUNCH_TOOLS` across the repository).

`scripts/fetch_inputs.sh` and `scripts/check_recovery.sh` copy these files into the usual `<inputs>/gbrunch/`
layout instead of cloning them, so every other script that expects that layout needs no change.

The weekly `.github/workflows/check-recovery.yml` gbrunch job still clones the *live* upstream (not this
vendored copy) to watch whether it ever starts moving again — if it does, and the change looks safe, update
`GBRUNCH_COMMIT`/`GBRUNCH_KIT_SHA` in scripts/pins.sh and re-vendor these same three files from the new commit.
