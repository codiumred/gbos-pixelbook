#!/usr/bin/env python3
"""Ask Google which recovery build is current for a Googlebook model.

Google publishes a catalog of its recovery images:
  https://dl.google.com/dl/edgedl/device/recovery/production_recovery.json
Each entry has the device, the build, the download URL, the date and the MD5 of the ZIP.

  recovery_catalog.py [device]          prints shell assignments, for eval or sourcing (default device: ruby)
  recovery_catalog.py --list            prints one line per device

Prints, for example:
  LATEST_BUILD=16693588
  LATEST_ID=16693588_CL3B.260622.276.R5
  LATEST_URL=https://dl.google.com/device/recovery/ruby-user/16693588/recovery.zip
  LATEST_ZIP_MD5=3ffdac37db9c80bc90a1384c0afdd73e
  LATEST_DATE=2026-11-06
"""
import json
import os
import shlex
import sys
import urllib.request

CATALOG = os.environ.get("RECOVERY_CATALOG_URL", "https://dl.google.com/dl/edgedl/device/recovery/production_recovery.json")


def fetch():
    with urllib.request.urlopen(CATALOG, timeout=60) as r:
        return json.load(r)


def main():
    args = sys.argv[1:]
    entries = fetch()
    if args[:1] == ["--list"]:
        for e in entries:
            print(e["device"], e["buildidentifier"], e["dateupdated"], e["channel"], e["url"])
        return 0
    device = args[0] if args else "ruby"
    found = [e for e in entries if e.get("device") == device]
    if not found:
        sys.exit("recovery_catalog: no entry for device %r; the catalog has: %s"
                 % (device, ", ".join(sorted(e.get("device", "?") for e in entries))))
    e = max(found, key=lambda x: x.get("dateupdated", ""))
    build = e["buildidentifier"].split("_")[0]
    if not build.isdigit() or not e["url"].startswith("https://dl.google.com/"):
        sys.exit("recovery_catalog: unexpected catalog entry: %r" % (e,))
    for k, v in (("LATEST_BUILD", build), ("LATEST_ID", e["buildidentifier"]), ("LATEST_URL", e["url"]),
                 ("LATEST_ZIP_MD5", e.get("md5", "")), ("LATEST_DATE", e.get("dateupdated", ""))):
        print("%s=%s" % (k, shlex.quote(str(v))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
