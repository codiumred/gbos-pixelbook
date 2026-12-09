#!/usr/bin/env python3
"""Make gbrunch's V7 assembler work with a Google recovery build it was not validated on.

gbrunch's assembler is tied to one recovery build (16452207) in more places than the image hash. Everything below is a
fact about that one build, written down as a constant:

  * the byte offset of the vendor_a partition               (OFFSET in payload/native_vendor_in_vm.py, in the tool VM)
  * the byte offset of the partition that holds 13 modules   (payload/modules.json, in the tool VM)
  * the SHA-256 of each of those 13 modules                  (payload/modules.json and native-assets.json)
  * the SHA-256 of Google's kernel                           (native-assets.json)
  * the SHA-256 of the tool VM's initrd                      (native-assets.json)

When Google ships a new build, the partitions move or the modules are rebuilt, and the assembler stops inside the tool VM
(AssertionError at native_vendor_in_vm.py line 95: the module hash). Nothing is wrong with the new image.

This script reads the new image the way the assembler would, and writes a copy of the kit's asset directory in which those
constants describe the new image. Hash checks become facts read from the image, and they are replaced by two checks that
mean something:

  1. the kernel in boot_a must be the kernel this repository builds from source (same release string), and
  2. every module the kit copies must be built for the same kernel generation (vermagic), and must exist.

Both checks stop the build with a message that says what changed. That is the real limit of this approach: a new build
with a new kernel needs new kernel source (scripts/pins.sh), and a new build that renames or removes things the vendor
policy rules refer to needs new rules. Those are not constants to be re-read, and the build says so.

  retarget_kit.py <recovery.raw> <kit assets dir> <output assets dir> [--kernel-release R] [--report FILE]
  retarget_kit.py <recovery.raw> <kit assets dir> --check            (read and judge only; write nothing)

Exit status: 0 compatible (output written when something had to change), 2 not compatible, 1 error.
--allow-kernel-change (or ALLOW_KERNEL_CHANGE=1) turns the kernel check into a warning. Use it only to find out how far a
build with another kernel gets; the image it makes will not match the kernel this repository builds.
Needs dump.erofs with --cat (erofs-utils 1.8.5 or newer), which the build needs anyway.
"""
import argparse
import gzip
import hashlib
import json
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys

# Logical partitions that can hold the modules the kit copies, in the order they are tried.
MODULE_PARTITIONS = ("vendor_dlkm_a", "system_dlkm_a", "vendor_a", "system_a")
MARKER = ".retargeted"
GENERATION = re.compile(r"^\d+\.\d+\.\d+-android\d+-\d+")


class Incompatible(Exception):
    """The new image differs in a way this script must not paper over."""


def sha256(b):
    return hashlib.sha256(b).hexdigest()


# ---------------------------------------------------------------------------------------------------------- cpio (newc)
def cpio_parse(data):
    """All members of a (possibly concatenated) newc archive as {name: (mode, bytes)}; later members win."""
    out, p = {}, 0
    while p + 110 <= len(data):
        if data[p:p + 6] != b"070701":
            if data[p:p + 1] == b"\0":                 # zero padding between archives
                p += 1
                continue
            raise ValueError("initrd is not a newc cpio archive at byte %d" % p)
        f = [int(data[p + 6 + i:p + 14 + i], 16) for i in range(0, 104, 8)]
        mode, size, namesize = f[1], f[6], f[11]
        name = data[p + 110:p + 110 + namesize - 1].decode()
        p = (p + 110 + namesize + 3) & ~3
        body = data[p:p + size]
        p = (p + size + 3) & ~3
        if name != "TRAILER!!!":
            out[name] = (mode, body)
    return out


def cpio_entry(name, body, mode, inode):
    n = name.encode() + b"\0"
    head = b"070701" + b"".join(b"%08x" % v for v in [inode, mode, 0, 0, 1, 0, len(body), 0, 0, 0, 0, len(n), 0]) + n
    return head + bytes(-len(head) % 4) + body + bytes(-len(body) % 4)


# --------------------------------------------------------------------------------------------------------- recovery image
class Recovery:
    def __init__(self, path, kit):
        sys.path.insert(0, str(kit))
        import inspect_recovery as ir                  # the kit's own GPT/liblp reader
        self.ir, self.path = ir, str(path)
        self.f = open(path, "rb")
        self.parts = {p["name"]: p for p in ir.gpt(self.f)}
        if "super" not in self.parts:
            raise Incompatible("the image has no 'super' partition")
        lp = ir.liblp(self.f, self.parts["super"]["offset"])
        slot = next(s for s in lp["slots"] if not s.get("empty"))      # slot 0 = the _a partitions
        self.logical = {p["name"]: p for p in slot["partitions"] if p["extents"]}

    def logical_offset(self, name):
        p = self.logical.get(name)
        if p is None:
            return None
        if len(p["extents"]) != 1 or p["extents"][0]["absolute_offset"] is None:
            raise Incompatible("%s is split into %d extents; one offset cannot describe it" % (name, len(p["extents"])))
        return p["extents"][0]["absolute_offset"]

    def is_erofs(self, offset):
        self.f.seek(offset + 1024)
        return self.f.read(4) == bytes.fromhex("e2e1f5e0")

    def erofs_cat(self, offset, path):
        r = subprocess.run(["dump.erofs", "--offset=%d" % offset, "--path=" + path, "--cat", self.path],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return r.stdout if r.returncode == 0 and r.stdout else None

    def boot_kernel(self):
        """The kernel as the assembler takes it: bytes 4096.. of boot_a (boot header v4)."""
        p = self.parts["boot_a"]
        self.f.seek(p["offset"])
        b = self.f.read(min(p["bytes"], 128 << 20))
        if b[:8] != b"ANDROID!" or self.ir.u32(b, 40) != 4:
            raise Incompatible("boot_a is not an Android boot image, header version 4")
        return b[4096:4096 + self.ir.u32(b, 8)]


def erofs_tool_problem():
    """Why dump.erofs cannot be used, or None. An old one fails on every file, which looks like a missing module."""
    try:
        r = subprocess.run(["dump.erofs", "--help"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as e:
        return "cannot run dump.erofs: %s" % e
    if b"--cat" not in r.stdout:
        return "dump.erofs is too old: it has no --cat option. Install erofs-utils 1.8.5 or newer (Ubuntu 26.04 has it)."
    return None


def kernel_release(kernel):
    """Release string of an x86 bzImage, from its setup header (kernel_version, offset 0x20e)."""
    if kernel[0x202:0x206] != b"HdrS":
        raise Incompatible("boot_a does not hold an x86 bzImage")
    off = struct.unpack_from("<H", kernel, 0x20E)[0] + 0x200
    text = kernel[off:off + 200].split(b"\0")[0].decode(errors="replace")
    return text.split(" ")[0]


def vermagic(ko):
    m = re.search(rb"vermagic=([^\0 ]+)", ko)
    return m.group(1).decode() if m else None


# ------------------------------------------------------------------------------------------------------------------ main
def gather(rec, payload_modules):
    """Everything the assembler hard-codes, read from the image."""
    facts = {"kernel": None, "vendor_offset": None, "modules": []}
    k = rec.boot_kernel()
    facts["kernel"] = {"sha256": sha256(k), "release": kernel_release(k)}
    facts["vendor_offset"] = rec.logical_offset("vendor_a")
    if facts["vendor_offset"] is None or not rec.is_erofs(facts["vendor_offset"]):
        raise Incompatible("vendor_a was not found as an EROFS partition in the new image")
    candidates = [(n, rec.logical_offset(n)) for n in MODULE_PARTITIONS if rec.logical_offset(n) is not None]
    candidates = [(n, o) for n, o in candidates if rec.is_erofs(o)]
    for m in payload_modules:
        for pname, off in candidates:
            ko = rec.erofs_cat(off, m["path"])
            if ko:
                facts["modules"].append({"file": m["file"], "path": m["path"], "partition": pname, "offset": off,
                                         "sha256": sha256(ko), "vermagic": vermagic(ko)})
                break
        else:
            raise Incompatible("the new image has no %s in %s: Google dropped or moved a module the kit needs"
                               % (m["path"], ", ".join(n for n, _ in candidates)))
    return facts


def judge(facts, kernel_release_pin, allow_kernel_change):
    """Raise Incompatible for what cannot be re-derived. Returns warnings."""
    warn = []
    rel = facts["kernel"]["release"]
    if kernel_release_pin and rel != kernel_release_pin:
        msg = ("Google's kernel in this build is %s, but this repository builds %s from source (scripts/pins.sh). "
               "A new kernel needs new kernel source and a new patch set; the assembler cannot fix that."
               % (rel, kernel_release_pin))
        if not allow_kernel_change:
            raise Incompatible(msg)
        warn.append(msg + " Continuing because the kernel change was allowed.")
    gen = GENERATION.match(rel)
    if not gen:
        raise Incompatible("cannot read a kernel generation from %r" % rel)
    for m in facts["modules"]:
        vm = m["vermagic"]
        if not vm or not vm.startswith(gen.group(0)):
            raise Incompatible("%s is built for %s, not for the kernel generation %s of this build"
                               % (m["file"], vm, gen.group(0)))
    return warn


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("recovery")
    ap.add_argument("kit_assets", type=pathlib.Path)
    ap.add_argument("output", type=pathlib.Path, nargs="?")
    ap.add_argument("--check", action="store_true", help="judge only, write nothing")
    ap.add_argument("--kernel-release", default=os.environ.get("GOOGLE_KERNEL_RELEASE", ""),
                    help="release string of the kernel this repository builds (default: $GOOGLE_KERNEL_RELEASE)")
    ap.add_argument("--allow-kernel-change", action="store_true", default=os.environ.get("ALLOW_KERNEL_CHANGE") == "1")
    ap.add_argument("--report", type=pathlib.Path, help="write what was found and changed as JSON")
    a = ap.parse_args()
    if not a.check and not a.output:
        ap.error("give an output directory, or --check")
    kit = a.kit_assets.resolve()
    problem = erofs_tool_problem()
    if problem:
        print("retarget_kit: " + problem, file=sys.stderr)
        return 1

    manifest = json.loads((kit / "native-assets.json").read_text())
    initrd_gz = (kit / "tool-initrd.gz").read_bytes()
    initrd = gzip.decompress(initrd_gz)
    members = cpio_parse(initrd)
    script = members["payload/native_vendor_in_vm.py"][1].decode()
    payload_modules = json.loads(members["payload/modules.json"][1])
    old_vendor = int(re.search(r"^OFFSET=(\d+)", script, re.M).group(1))

    report = {"recovery": a.recovery, "ok": False, "changes": [], "warnings": []}
    try:
        rec = Recovery(a.recovery, kit)
        facts = gather(rec, payload_modules)
        report["warnings"] = judge(facts, a.kernel_release, a.allow_kernel_change)
    except Incompatible as e:
        report["error"] = str(e)
        if a.report:
            a.report.write_text(json.dumps(report, indent=2) + "\n")
        print("retarget_kit: NOT COMPATIBLE: %s" % e, file=sys.stderr)
        return 2
    report["facts"] = facts

    # what differs from what the kit hard-codes
    changes = []
    if facts["vendor_offset"] != old_vendor:
        changes.append("vendor_a offset %d -> %d" % (old_vendor, facts["vendor_offset"]))
    old = {m["file"]: m for m in payload_modules}
    by_file = {m["file"]: m for m in manifest["modules"]}
    moved = [m for m in facts["modules"] if m["offset"] != old[m["file"]]["offset"]]
    rebuilt = [m for m in facts["modules"] if m["sha256"] != by_file[m["file"]]["sha256"] or m["sha256"] != old[m["file"]]["sha256"]]
    if moved:
        changes.append("%d of %d modules moved: %s offset %d -> %d" % (len(moved), len(facts["modules"]), moved[0]["partition"],
                                                                      old[moved[0]["file"]]["offset"], moved[0]["offset"]))
    if rebuilt:
        changes.append("%d of %d modules differ in content: %s" % (len(rebuilt), len(facts["modules"]),
                                                                  ", ".join(m["file"] for m in rebuilt[:4]) + (", ..." if len(rebuilt) > 4 else "")))
    if facts["kernel"]["sha256"] != manifest["google_kernel_sha256"]:
        changes.append("kernel sha256 %s -> %s (same release %s)" % (manifest["google_kernel_sha256"][:12],
                                                                    facts["kernel"]["sha256"][:12], facts["kernel"]["release"]))
    report["changes"] = changes
    report["ok"] = True
    if a.report:
        a.report.write_text(json.dumps(report, indent=2) + "\n")
    print("retarget_kit: compatible: kernel %s, %d modules (%s), vendor_a at %d"
          % (facts["kernel"]["release"], len(facts["modules"]), facts["modules"][0]["partition"], facts["vendor_offset"]))
    for w in report["warnings"]:
        print("retarget_kit: warning: " + w, file=sys.stderr)
    if not changes:
        print("retarget_kit: the kit's constants already describe this image; nothing to change")
        return 0
    for c in changes:
        print("retarget_kit: changed: " + c)
    if a.check:
        return 0

    # ---- write the retargeted copy of the asset directory (big files are linked, not copied)
    out = a.output.resolve()
    if out.exists():
        if not (out / MARKER).is_file():       # only ever delete a directory this script made
            print("retarget_kit: %s exists and was not made by this script; remove it or choose another" % out, file=sys.stderr)
            return 1
        shutil.rmtree(out)
    out.mkdir(parents=True)
    (out / MARKER).write_text("made by image/retarget_kit.py; safe to delete\n")
    for p in kit.iterdir():
        if p.name not in ("native-assets.json", "tool-initrd.gz"):
            (out / p.name).symlink_to(p)

    new_script = re.sub(r"^OFFSET=\d+.*$", "OFFSET=%d  # vendor_a of the recovery build being assembled (image/retarget_kit.py)"
                        % facts["vendor_offset"], script, count=1, flags=re.M)
    new_modules = [dict(m, offset=n["offset"], sha256=n["sha256"]) for m, n in zip(payload_modules, facts["modules"])]
    overlay = (cpio_entry("payload/native_vendor_in_vm.py", new_script.encode(), 0o100644, 960001)
               + cpio_entry("payload/modules.json", (json.dumps(new_modules, indent=1) + "\n").encode(), 0o100644, 960002)
               + cpio_entry("TRAILER!!!", b"", 0, 960003))
    new_initrd = gzip.compress(initrd + overlay, mtime=0)      # later members replace earlier ones, as in gbrunch's own overlays
    (out / "tool-initrd.gz").write_bytes(new_initrd)

    manifest["files"]["tool-initrd.gz"] = sha256(new_initrd)
    manifest["google_kernel_sha256"] = facts["kernel"]["sha256"]
    for v in manifest["modules"]:
        v["sha256"] = next(m["sha256"] for m in facts["modules"] if m["file"] == v["file"])
    (out / "native-assets.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("retarget_kit: wrote %s" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
