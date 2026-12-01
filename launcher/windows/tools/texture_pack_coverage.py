#!/usr/bin/env python3
"""Report how a Citra/Azahar texture pack lines up with a runtime texture hash dump.

Zakuro can write the hashes it sees with ZAKURO_TEXTURE_HASHES=<file> (see
crates/zakuro-gpu/src/pack.rs) in the format:

    <width>x<height> <format> <cityhash of the bytes> <cityhash of the rows>

This tool reads that dump and a pack folder (the original 430 PNGs, no need to
rename anything), reports coverage, and can write a pack.json whose textures
map points runtime hashes at the original files. Run it on the host; it needs
only Python 3.
"""

import argparse
import json
import os
import re
import sys

NAME = re.compile(r"tex1_(\d+)x(\d+)_([0-9A-Fa-f]+)_(\d+)(?:_mip\d+)?\.png$", re.IGNORECASE)


def pack_files(root):
    entries = []
    for dirpath, _, names in os.walk(root):
        for name in names:
            if not name.lower().endswith(".png") or ".norm." in name.lower():
                continue
            match = NAME.search(name)
            if not match:
                continue
            rel = os.path.relpath(os.path.join(dirpath, name), root).replace(os.sep, "/")
            entries.append({
                "file": rel,
                "width": int(match.group(1)),
                "height": int(match.group(2)),
                "hash": int(match.group(3), 16),
                "format": int(match.group(4)),
            })
    return entries


def runtime_hashes(path):
    lookups = []
    with open(path, "r", encoding="utf-8", errors="replace") as dump:
        for line in dump:
            fields = line.split()
            if len(fields) < 4 or "x" not in fields[0]:
                continue
            try:
                width, height = (int(value) for value in fields[0].split("x", 1))
                lookups.append({
                    "width": width,
                    "height": height,
                    "format": int(fields[1]),
                    "bytes": int(fields[2], 16),
                    "rows": int(fields[3], 16),
                })
            except ValueError:
                continue
    return lookups


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("pack", help="pack folder with the original PNGs and pack.json")
    parser.add_argument("hashes", help="ZAKURO_TEXTURE_HASHES runtime dump")
    parser.add_argument("--write-pack-json", metavar="PATH", help="write a pack.json with runtime hash mappings")
    args = parser.parse_args()

    entries = pack_files(args.pack)
    if not entries:
        print("no tex1_<w>x<h>_<hash>_<fmt>.png pictures in", args.pack, file=sys.stderr)
        return 2
    lookups = runtime_hashes(args.hashes)
    rows = {}
    byte_hashes = {}
    for lookup in lookups:
        rows.setdefault(lookup["rows"], lookup)
        byte_hashes.setdefault(lookup["bytes"], lookup)

    by_hash = {}
    for entry in entries:
        by_hash.setdefault(entry["hash"], entry)

    row_hits = [entry for entry in entries if entry["hash"] in rows]
    byte_hits = [entry for entry in entries if entry["hash"] in byte_hashes]
    requested = {entry["hash"] for entry in entries if entry["hash"] in rows or entry["hash"] in byte_hashes}
    matching_lookups = [lookup for lookup in lookups if lookup["rows"] in by_hash or lookup["bytes"] in by_hash]
    pack_present_lookups = [lookup for lookup in lookups if lookup["rows"] in by_hash or lookup["bytes"] in by_hash]

    print("pack: {} tex1 pictures".format(len(entries)))
    print("runtime dump: {} unique texture hashes".format(len(lookups)))
    print("pack pictures present in the dump: {} rows, {} bytes, {} either".format(
        len(row_hits), len(byte_hits), len(requested)))
    print("runtime lookups that match a pack picture: {} of {}".format(
        len(matching_lookups), len(lookups)))
    # the meaningful mapping coverage: of the lookups the pack says it covers,
    # how many the runtime actually mapped
    if pack_present_lookups:
        coverage = 100.0 * len(matching_lookups) / len(pack_present_lookups)
        print("mapping coverage of pack-present lookups: {:.1f}%".format(coverage))
    else:
        print("mapping coverage: no runtime lookup requests a pack picture in this dump")
    missing = [entry["file"] for entry in entries if entry["hash"] not in rows and entry["hash"] not in byte_hashes]
    print("pack pictures not requested by this dump: {} (their hash is absent, not mismatched)".format(len(missing)))

    if args.write_pack_json:
        try:
            with open(os.path.join(args.pack, "pack.json"), "r", encoding="utf-8") as old:
                document = json.load(old)
        except (OSError, ValueError):
            document = {"options": {"use_new_hash": False, "flip_png_files": False}}
        document.setdefault("textures", {})
        mapped = 0
        for entry in entries:
            runtime = rows.get(entry["hash"])
            if runtime is None:
                runtime = byte_hashes.get(entry["hash"])
            if runtime is None:
                continue
            key = "{:016X}".format(runtime["rows"])
            if key not in document["textures"]:
                document["textures"][key] = entry["file"]
                mapped += 1
        with open(args.write_pack_json, "w", encoding="utf-8") as out:
            json.dump(document, out, ensure_ascii=False, indent=2, sort_keys=True)
            out.write("\n")
        print("wrote {} pack.json mappings to {}".format(mapped, args.write_pack_json))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
