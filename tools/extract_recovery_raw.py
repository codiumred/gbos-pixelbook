#!/usr/bin/env python3
"""Extract the raw disk image from Google's recovery ZIP as a sparse file (19 GB apparent, about 8 GB on disk).

  extract_recovery_raw.py <recovery.zip> <output.raw>
"""
import sys
import zipfile

z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.endswith(".bin")]
assert len(names) == 1, names
with z.open(names[0]) as f, open(sys.argv[2], "wb") as out:
    total = 0
    while True:
        b = f.read(1 << 20)
        if not b:
            break
        if b.strip(b"\0"):
            out.write(b)
        else:
            out.seek(len(b), 1)
        total += len(b)
    out.truncate(total)
