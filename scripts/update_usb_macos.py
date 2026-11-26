#!/usr/bin/env python3
"""
Fast in-place USB updater for Googlebook OS on macOS.

Instead of flashing all 28.7 GB (which takes ~40 minutes on USB flash drives),
this script writes only:
  - Mutable/customized build partitions: EFI-SYSTEM, GBRUNCH (/oem), GBVENDOR
  - Runtime partitions (reset to a fresh clean boot state): GBLOG, metadata,
    misc, frp_persist, desktop_security_persist, desktop_security_storage
  - Primary and Backup GPT tables
  - Any other partition that actually differs from what is already on the stick

That last point used to require a separate --base image, and silently fell back to
writing *only* the two bullets above when --base was not given -- which leaves
system/vendor/boot/kernel stale on the stick with no warning if they changed between
builds. Now, with --disk given, the script reads each partition straight off the
attached stick to diff against, so there is no separate --base file to remember (and
no way to forget it and get a silent partial update). --base still works, as an
override for diffing against a file instead of the physical disk.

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


def read_exact(dev, pos, n):
    """Read exactly n bytes at pos from a raw device (a short read is returned as is only at the very end)."""
    dev.seek(pos)
    out = b""
    while len(out) < n:
        chunk = dev.read(n - len(out))
        if not chunk:
            break
        out += chunk
    return out


def flush_device(dev):
    """Ask the stick to empty its own write cache (macOS F_FULLFSYNC), so a read-back sees the flash, not the cache."""
    try:
        import fcntl
        fcntl.fcntl(dev.fileno(), fcntl.F_FULLFSYNC)
    except Exception:
        try:
            os.fsync(dev.fileno())
        except OSError:
            pass


def check_layout_matches(disk_parts_by_name, new_parts, skip_names):
    """Every partition the new image and the disk share (other than ones being skipped, e.g. userdata) must sit at
    the same offset and size. A previous version of this script checked only 4 hard-coded names; a stick whose
    *other* partitions had moved (e.g. after a differently-laid-out build) would pass that check and then get a
    partition's new content written at an offset the disk's own GPT does not actually have reserved for it."""
    mismatches = []
    for p in new_parts:
        if p["name"] in skip_names:
            continue
        dp = disk_parts_by_name.get(p["name"])
        if dp is None:
            mismatches.append(f"{p['name']}: not present on the disk")
        elif dp["offset"] != p["offset"] or dp["size"] != p["size"]:
            mismatches.append(
                f"{p['name']}: disk has offset={dp['offset']} size={dp['size']}, "
                f"image has offset={p['offset']} size={p['size']}"
            )
    return mismatches


def main():
    ap = argparse.ArgumentParser(description="Fast in-place Googlebook OS USB updater for macOS")
    ap.add_argument("--disk", help="Target whole disk device, e.g. /dev/disk4")
    ap.add_argument("--image", default="omnigul.raw", help="New raw image to write (default: omnigul.raw)")
    ap.add_argument("--base", help="Diff against this file instead of the attached disk "
                                   "(e.g. to plan an update before the stick is in hand)")
    ap.add_argument("--include-userdata", action="store_true", help="Also write the 8 GB userdata partition")
    ap.add_argument("--no-verify", action="store_true", help="Skip reading everything back after the write")
    ap.add_argument("--write", action="store_true", help="Actually write to the USB stick (otherwise dry-run)")
    args = ap.parse_args()

    if not os.path.isfile(args.image):
        print(f"Image not found: {args.image}", file=sys.stderr)
        return 1

    img_len = os.path.getsize(args.image)
    disk_dev = rdisk_dev = None
    if args.disk:
        disk_dev = args.disk
        if disk_dev.startswith("/dev/rdisk"):
            disk_dev = "/dev/disk" + disk_dev[len("/dev/rdisk"):]
        rdisk_dev = "/dev/rdisk" + disk_dev[len("/dev/disk"):]

    with open(args.image, "rb") as f_new:
        gn = read_gpt(f_new)
        skip_names = {p["name"] for p in gn["parts"] if p["name"].startswith("userdata")} if not args.include_userdata else set()

        # Diff source: an explicit --base file, or (by default, when --disk is given) the disk itself -- there is
        # no silent third option that writes only ALWAYS_WRITE and skips everything else without saying so.
        f_old = None
        old_label = None
        dev = None
        if args.base:
            f_old = open(args.base, "rb")
            old_label = f"base image {args.base}"
        elif disk_dev:
            info = check_macos_usb_disk(disk_dev, img_len)
            print(f"Target USB disk: {disk_dev} ({info.get('MediaName', 'USB')}, {info.get('TotalSize', 0) / (1024**3):.1f} GB)")
            try:
                dev = open(rdisk_dev, "rb", buffering=0)
            except PermissionError:
                print(f"Error: reading {rdisk_dev} needs root, even for a dry run (the plan is computed by reading "
                      f"the stick). Re-run with sudo.", file=sys.stderr)
                return 1
            try:
                gd = read_gpt(dev)
            except Exception as e:
                print(f"Error: cannot read an existing GPT on {disk_dev} ({e}). Do a full dd flash first.", file=sys.stderr)
                dev.close()
                return 1
            disk_parts_by_name = {p["name"]: p for p in gd["parts"]}
            mismatches = check_layout_matches(disk_parts_by_name, gn["parts"], skip_names)
            if mismatches:
                print(f"Disk {disk_dev}'s partition layout does not match {args.image} -- a partial update is not "
                      f"safe (an untouched partition's bytes would end up at the wrong offset):", file=sys.stderr)
                for m in mismatches:
                    print(f"  {m}", file=sys.stderr)
                print("Do a full dd flash first (see docs/omnigul.md); partial updates can resume after that.", file=sys.stderr)
                dev.close()
                return 1
            f_old = dev
            old_label = f"what is already on {disk_dev}"
        else:
            print("WARNING: no --disk and no --base, so there is nothing to diff against. Only the always-refreshed", file=sys.stderr)
            print("partitions and the GPT tables will be planned -- system/vendor/boot/kernel will NOT be included", file=sys.stderr)
            print("even if they changed. Pass --disk (recommended) or --base <previous .raw> instead.\n", file=sys.stderr)

        try:
            plan = []
            for r in [gn["primary"]] + gn["parts"] + [gn["backup"]]:
                name = r["name"]
                if name in skip_names:
                    continue
                why = None
                if name.startswith("("):
                    why = "GPT partition table (always rewritten)"
                elif name in ALWAYS_WRITE:
                    why = "boot/oem/vendor or runtime state (always refreshed)"
                elif f_old:
                    if range_sha256(f_new, r["offset"], r["size"]) != range_sha256(f_old, r["offset"], r["size"]):
                        why = f"changed vs {old_label}"
                if why:
                    plan.append({
                        "name": name,
                        "offset": r["offset"],
                        "size": r["size"],
                        "why": why,
                    })
        finally:
            if f_old is not None:
                f_old.close()  # closes dev too, if that is what f_old is; reopened below before any write

        total_write = sum(p["size"] for p in plan)
        print(f"\nUpdate plan for {args.image} ({img_len / (1024**3):.2f} GB total):")
        for p in plan:
            print(f"  {p['name']:28s}  {p['size'] / (1024**2):7.1f} MiB  @ {p['offset']:12d}  ({p['why']})")
        print(f"\nTotal to write: {total_write / (1024**2):.1f} MiB in {len(plan)} regions "
              f"(instead of {img_len / (1024**2):.1f} MiB full flash).\n")

        if not disk_dev:
            print("External physical disks currently attached:")
            subprocess.run(["diskutil", "list", "external", "physical"], check=False)
            print("\nRe-run with: sudo python3 scripts/update_usb_macos.py --disk /dev/diskN --image "
                  f"{args.image} --write")
            return 0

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
        # Reopen for writing: the diff-phase handle (if any) was read-only and is already closed above, and
        # unmountDisk can invalidate a previously-open fd on the raw device on some macOS versions regardless.
        with open(rdisk_dev, "r+b", buffering=0) as dev:
            # Re-verify immediately before writing: the disk could have changed since the diff phase above (a
            # different stick now at the same /dev path, or re-plugged).
            try:
                gd = read_gpt(dev)
                disk_parts_by_name = {p["name"]: p for p in gd["parts"]}
                mismatches = check_layout_matches(disk_parts_by_name, gn["parts"], skip_names)
                if mismatches:
                    raise RuntimeError(f"layout mismatch on {mismatches[0]}; please perform a full dd flash first")
            except Exception as e:
                print(f"Error verifying existing layout on {disk_dev}: {e}", file=sys.stderr)
                return 1

            try:
                for p in ordered:
                    mb = p["size"] / (1024**2)
                    print(f"  Writing {p['name']:28s} ({mb:6.1f} MiB) ...", end="", flush=True)
                    rt0 = time.time()
                    wrote = skipped = 0
                    pos, left = p["offset"], p["size"]
                    f_new.seek(pos)
                    while left > 0:
                        n = min(chunk_sz, left)
                        buf = f_new.read(n)
                        if len(buf) != n:
                            raise RuntimeError(f"Short read from image for {p['name']}")
                        # a chunk that already matches is not written again: this is what makes a re-run after an
                        # interruption cheap (only what is still wrong gets written), and spares the stick's flash
                        if read_exact(dev, pos, n) == buf:
                            skipped += n
                        else:
                            dev.seek(pos)
                            done = 0
                            while done < n:
                                w = dev.write(buf[done:])
                                if not w:
                                    raise RuntimeError(f"Write returned 0 on {rdisk_dev}")
                                done += w
                            wrote += n
                        pos += n
                        left -= n
                    print(f" done in {time.time() - rt0:.1f}s (wrote {wrote / (1024**2):.0f} MiB, already right {skipped / (1024**2):.0f} MiB)")
                flush_device(dev)
                if not args.no_verify:
                    print("\nVerifying: reading everything that was planned back from the stick ...")
                    bad = []
                    for p in plan:
                        f_new.seek(p["offset"])
                        pos, left, ok = p["offset"], p["size"], True
                        while left > 0:
                            n = min(chunk_sz, left)
                            if read_exact(dev, pos, n) != f_new.read(n):
                                ok = False
                                break
                            pos += n
                            left -= n
                        print(f"  {p['name']:28s} {'ok' if ok else 'MISMATCH at byte ' + str(pos)}")
                        if not ok:
                            bad.append(p["name"])
                    if bad:
                        print(f"\nVERIFY FAILED for: {', '.join(bad)}. The stick did not keep what was written to it "
                              f"(a failing stick does this silently). Do not boot it; run this command again, and if "
                              f"it fails again use another stick.", file=sys.stderr)
                        return 3
            except OSError as e:
                print(f"\n\nI/O error on {rdisk_dev}: {e}", file=sys.stderr)
                print("The stick stopped answering (\"Device not configured\" means it dropped off the USB bus: "
                      "power, a loose connection, a hub, overheating, or a failing stick).", file=sys.stderr)
                print("The stick is half-updated and will not boot yet. Unplug it, plug it into a port directly on the "
                      "Mac, check the disk number, and run the same command again: chunks already written are skipped, "
                      "so it resumes quickly.", file=sys.stderr)
                return 2

        elapsed = time.time() - t0
        print(f"\nSuccessfully updated {disk_dev} in {elapsed:.1f}s!")
        subprocess.run(["diskutil", "unmountDisk", disk_dev], check=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())

