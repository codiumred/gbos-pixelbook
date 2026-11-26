#!/usr/bin/env python3
"""
Fast in-place USB updater for Googlebook OS on macOS.

Instead of flashing all 28.7 GB (which takes ~40 minutes on USB flash drives),
this script writes only:
  - Mutable/customized build partitions: EFI-SYSTEM, GBRUNCH (/oem), GBVENDOR
  - Runtime partitions (reset to a fresh clean boot state): GBLOG, metadata,
    misc, frp_persist, desktop_security_persist, desktop_security_storage
  - Primary and Backup GPT tables
  - Any other partition whose SHA-256 differs from --base (if --base is given)

Total written is ~690 MB instead of 28,759 MB (~25 seconds on a USB 3 stick).

Usage:
  python3 scripts/update_usb_macos.py                          # list external USB disks & show dry-run plan
  sudo python3 scripts/update_usb_macos.py --disk /dev/disk4 --image omnigul.raw --write
"""
import argparse
import hashlib
import os
import plistlib
import struct
import subprocess
import sys
import time

SECTOR = 512
ALWAYS_WRITE = {
    "EFI-SYSTEM",
    "GBRUNCH",
    "GBVENDOR",
    "GBLOG",
    "metadata",
    "misc",
    "frp_persist",
    "desktop_security_persist",
    "desktop_security_storage",
}


def read_gpt(f):
    f.seek(SECTOR)
    hdr = f.read(SECTOR)
    if hdr[:8] != b"EFI PART":
        raise RuntimeError("No GPT header found at LBA 1")
    backup_lba = struct.unpack_from("<Q", hdr, 32)[0]
    ent_lba = struct.unpack_from("<Q", hdr, 72)[0]
    count, esz = struct.unpack_from("<II", hdr, 80)
    table_bytes = count * esz
    table_sectors = (table_bytes + SECTOR - 1) // SECTOR
    f.seek(ent_lba * SECTOR)
    ents = f.read(table_bytes)
    parts = []
    for i in range(count):
        e = ents[i * esz : (i + 1) * esz]
        if all(b == 0 for b in e[:16]):
            continue
        first_lba, last_lba, attr = struct.unpack_from("<QQQ", e, 32)
        name = e[56:128].decode("utf-16le", errors="ignore").rstrip("\x00")
        parts.append({
            "index": i + 1,
            "name": name,
            "offset": first_lba * SECTOR,
            "size": (last_lba - first_lba + 1) * SECTOR,
            "type_guid": e[:16],
            "uniq_guid": e[16:32],
        })
    primary = {
        "name": "(primary GPT)",
        "offset": 0,
        "size": (ent_lba + table_sectors) * SECTOR,
    }
    backup = {
        "name": "(backup GPT)",
        "offset": (backup_lba - table_sectors) * SECTOR,
        "size": (table_sectors + 1) * SECTOR,
    }
    return {"parts": parts, "primary": primary, "backup": backup}


def range_sha256(f, offset, size):
    h = hashlib.sha256()
    f.seek(offset)
    left = size
    chunk = 4 * 1024 * 1024
    while left > 0:
        n = min(chunk, left)
        buf = f.read(n)
        if not buf:
            raise RuntimeError(f"Short read at offset {f.tell()}")
        h.update(buf)
        left -= len(buf)
    return h.hexdigest()


def check_macos_usb_disk(disk_dev, min_size):
    out = subprocess.check_output(["diskutil", "info", "-plist", disk_dev])
    info = plistlib.loads(out)
    if info.get("Internal", True):
        raise RuntimeError(f"Refusing to write to internal disk {disk_dev}!")
    if not info.get("WholeDisk", False):
        raise RuntimeError(f"{disk_dev} is a partition, not a whole disk (use e.g. /dev/disk4)")
    total_size = info.get("TotalSize", 0)
    if total_size < min_size:
        raise RuntimeError(f"Disk {disk_dev} ({total_size} bytes) is smaller than image ({min_size} bytes)")
    return info


def main():
    ap = argparse.ArgumentParser(description="Fast in-place Googlebook OS USB updater for macOS")
    ap.add_argument("--disk", help="Target whole disk device, e.g. /dev/disk4")
    ap.add_argument("--image", default="omnigul.raw", help="New raw image to write (default: omnigul.raw)")
    ap.add_argument("--base", help="Optional previous raw image to diff all partitions against")
    ap.add_argument("--include-userdata", action="store_true", help="Also write the 8 GB userdata partition")
    ap.add_argument("--write", action="store_true", help="Actually write to the USB stick (otherwise dry-run)")
    args = ap.parse_args()

    if not os.path.isfile(args.image):
        print(f"Image not found: {args.image}", file=sys.stderr)
        return 1

    img_len = os.path.getsize(args.image)
    with open(args.image, "rb") as f_new:
        gn = read_gpt(f_new)
        f_old = open(args.base, "rb") if args.base else None
        try:
            go = read_gpt(f_old) if f_old else None
            plan = []
            for r in [gn["primary"]] + gn["parts"] + [gn["backup"]]:
                name = r["name"]
                if not args.include_userdata and name.startswith("userdata"):
                    continue
                why = None
                if name.startswith("("):
                    why = "GPT partition table (always rewritten)"
                elif name in ALWAYS_WRITE:
                    why = "boot/oem/vendor or runtime state (always refreshed)"
                elif f_old:
                    if range_sha256(f_new, r["offset"], r["size"]) != range_sha256(f_old, r["offset"], r["size"]):
                        why = "changed vs base image"
                if why:
                    plan.append({
                        "name": name,
                        "offset": r["offset"],
                        "size": r["size"],
                        "why": why,
                    })
        finally:
            if f_old:
                f_old.close()

        total_write = sum(p["size"] for p in plan)
        print(f"Update plan for {args.image} ({img_len / (1024**3):.2f} GB total):")
        for p in plan:
            print(f"  {p['name']:28s}  {p['size'] / (1024**2):7.1f} MiB  @ {p['offset']:12d}  ({p['why']})")
        print(f"\nTotal to write: {total_write / (1024**2):.1f} MiB in {len(plan)} regions "
              f"(instead of {img_len / (1024**2):.1f} MiB full flash).\n")

        if not args.disk:
            print("External physical disks currently attached:")
            subprocess.run(["diskutil", "list", "external", "physical"], check=False)
            print("\nRe-run with: sudo python3 scripts/update_usb_macos.py --disk /dev/diskN --image "
                  f"{args.image} --write")
            return 0

        disk_dev = args.disk
        if disk_dev.startswith("/dev/rdisk"):
            disk_dev = "/dev/disk" + disk_dev[len("/dev/rdisk"):]
        rdisk_dev = "/dev/rdisk" + disk_dev[len("/dev/disk"):]

        info = check_macos_usb_disk(disk_dev, img_len)
        print(f"Target USB disk: {disk_dev} ({info.get('MediaName', 'USB')}, {info.get('TotalSize', 0) / (1024**3):.1f} GB)")

        if not args.write:
            print(f"Dry run complete. Add --write (with sudo) to update {disk_dev}.")
            return 0

        if os.geteuid() != 0:
            print("Error: --write requires root privileges (run with sudo).", file=sys.stderr)
            return 1

        print(f"Unmounting {disk_dev} ...")
        subprocess.run(["diskutil", "unmountDisk", disk_dev], check=True)

        # Write partitions first, GPT tables last
        ordered = [p for p in plan if not p["name"].startswith("(")] + [p for p in plan if p["name"].startswith("(")]
        t0 = time.time()
        chunk_sz = 4 * 1024 * 1024
        with open(rdisk_dev, "r+b", buffering=0) as dev:
            # Verify existing disk already holds a Googlebook GPT with matching immutable partitions (super, boot_a, etc.)
            try:
                gd = read_gpt(dev)
                disk_parts = {p["name"]: p for p in gd["parts"]}
                for p in gn["parts"]:
                    if p["name"] in ("boot_a", "super", "init_boot_a", "vendor_boot_a"):
                        dp = disk_parts.get(p["name"])
                        if not dp or dp["offset"] != p["offset"] or dp["size"] != p["size"]:
                            raise RuntimeError(
                                f"Disk {disk_dev} does not appear to have a matching Googlebook OS partition layout "
                                f"(mismatch on {p['name']}). Please perform a full dd flash first."
                            )
            except Exception as e:
                print(f"Error verifying existing layout on {disk_dev}: {e}", file=sys.stderr)
                return 1

            for p in ordered:
                mb = p["size"] / (1024**2)
                print(f"  Writing {p['name']:28s} ({mb:6.1f} MiB) ...", end="", flush=True)
                rt0 = time.time()
                f_new.seek(p["offset"])
                dev.seek(p["offset"])
                left = p["size"]
                while left > 0:
                    n = min(chunk_sz, left)
                    buf = f_new.read(n)
                    if len(buf) != n:
                        raise RuntimeError(f"Short read from image for {p['name']}")
                    written = 0
                    while written < n:
                        w = dev.write(buf[written:])
                        if not w:
                            raise RuntimeError(f"Write returned 0 on {rdisk_dev}")
                        written += w
                    left -= n
                dt = time.time() - rt0
                print(f" done in {dt:.1f}s")

        elapsed = time.time() - t0
        print(f"\nSuccessfully updated {disk_dev} in {elapsed:.1f}s!")
        subprocess.run(["diskutil", "unmountDisk", disk_dev], check=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())

