#!/usr/bin/env python3
"""Sets the CPU core count in an OpenCore config.plist that carries the AMD_Vanilla patches.

    set-cores.py <config.plist> <cores>      e.g.  set-cores.py /Volumes/EFI/EFI/OC/config.plist 4

The count must equal the number of cores the BIOS switches on (4 in the BIOS = 4 here, 6 = 6). It is byte 1 of the
Replace data of the four "Force cpuid_cores_per_package" kernel patches. A backup config.plist.bak is kept next to it.
"""
import plistlib
import shutil
import sys


def main():
    if len(sys.argv) != 3 or not sys.argv[2].isdigit() or not 1 <= int(sys.argv[2]) <= 255:
        sys.exit(__doc__)
    path, cores = sys.argv[1], int(sys.argv[2])
    with open(path, "rb") as fh:
        cfg = plistlib.load(fh)
    hit = []
    for p in cfg.get("Kernel", {}).get("Patch", []):
        if "cpuid_cores_per_package" in p.get("Comment", ""):
            r = bytearray(p["Replace"])
            before = r[1]
            r[1] = cores
            p["Replace"] = bytes(r)
            hit.append((p["Comment"].rsplit("|", 1)[-1].strip(), before))
    if len(hit) != 4:
        sys.exit(f"STOP expected 4 cpuid_cores_per_package patches, found {len(hit)}. Nothing was changed.")
    shutil.copy2(path, path + ".bak")
    with open(path, "wb") as fh:
        plistlib.dump(cfg, fh, sort_keys=False)
    for name, before in hit:
        print(f"macOS {name}: {before} -> {cores}")
    print(f"OK core count is now {cores} (backup: {path}.bak)")


if __name__ == "__main__":
    main()
