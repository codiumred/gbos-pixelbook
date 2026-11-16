#!/usr/bin/env python3
"""Run gbrunch's native-image assembler on a different official Googlebook recovery build.

gbrunch's assembler is validated against exactly one recovery build (16452207) and checks that in several places:

  * the SHA-256 of the recovery image (RAW_HASH in assemble_external_lab.py)
  * constants inside its tool VM: the byte offset of vendor_a, and the offset and SHA-256 of 13 kernel modules
  * the SHA-256 of Google's kernel, of the tool VM's initrd and of those modules, in native-assets.json

Those are sensible guards for a tool validated on one build, and they stop every new build, even when nothing that matters
has changed. This wrapper deals with them in two steps, and runs the assembler itself unchanged:

  1. image/retarget_kit.py reads the recovery image and checks what must still be true (Google's kernel is the one this
     repository builds from source, and every module the kit copies is built for that kernel). If so, it writes a copy of
     the kit's asset directory whose constants describe this image. If the kit already matches, nothing is written. If
     the build is not compatible, it stops here with a message that says why, before the VM and the long build.
  2. RAW_HASH is replaced with the hash pinned in scripts/pins.sh.

Every other check in the assembler still runs.

  RECOVERY_RAW_SHA=<sha256> GOOGLE_KERNEL_RELEASE=<release> python3 assemble_with_pin.py <assembler arguments>
                                                                   (run in the kit's assets directory)
"""
import os
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
assets = pathlib.Path.cwd()
if not (assets / "assemble_native_android.py").is_file():
    sys.exit("assemble_with_pin.py: run it from gbrunch's kit/assets directory")
want = os.environ.get("RECOVERY_RAW_SHA", "").strip().lower()
if len(want) != 64 or any(c not in "0123456789abcdef" for c in want):
    sys.exit("assemble_with_pin.py: set RECOVERY_RAW_SHA to the SHA-256 of the recovery image")


def option(name):
    for i, a in enumerate(sys.argv):
        if a == name and i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return None


# Step 1: make the kit's constants describe this image (only when they do not already).
recovery, output = option("--recovery-raw"), option("--output")
if recovery and option("--assets") is None and os.environ.get("RETARGET", "1") != "0":
    retargeted = pathlib.Path(output).resolve().with_name(pathlib.Path(output).name + ".kit")
    r = subprocess.run([sys.executable, str(HERE / "retarget_kit.py"), recovery, str(assets), str(retargeted)])
    if r.returncode != 0:
        sys.exit(r.returncode)
    if retargeted.is_dir():
        sys.argv += ["--assets", str(retargeted)]

# Step 2: the recovery image hash.
sys.path.insert(0, str(assets))
import assemble_external_lab as lab  # noqa: E402

if lab.RAW_HASH != want:
    print(f"assemble_with_pin: accepting recovery image {want[:12]}... instead of gbrunch's pinned {lab.RAW_HASH[:12]}...",
          flush=True)
    lab.RAW_HASH = want      # must happen before the next import, which copies the name

import assemble_native_android as native  # noqa: E402

native.main()
