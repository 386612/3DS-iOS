#!/usr/bin/env python3
"""Report how a Citra/Azahar texture pack lines up with the pinned Zakuro runtime.

Two diagnostic sources (see ios/zakuro-ios/docs/texture-coverage.md):

  * ZAKURO_TEXTURE_HASHES=<file>  every texture the title asked for:
        <width>x<height> <format> <cityhash of the bytes> <cityhash of the rows>
  * ZAKURO_TEXTURE_COVERAGE=<file>  the schema-1 field=value coverage report the
    runtime writes (matched/missed counts plus the miss reasons: shape, format,
    HD A4/font atlas, too big, no picture).

The tool validates the pack folder itself too (duplicate hashes, DDS/KTX files,
oversized names, pack.json flip mode and hash->file mappings) and reports a
health value the launcher UI can show. It can also write a pack.json whose
textures map points runtime hashes at the original files. Run it on the host; it
needs only Python 3.
"""

import argparse
import json
import os
import re
import sys
import tempfile

NAME = re.compile(r"tex1_(\d+)x(\d+)_([0-9A-Fa-f]+)_(\d+)(?:_mip\d+)?\.png$", re.IGNORECASE)
SUPPORTED_REPORT_SCHEMA = 1
RUNTIME_FIELDS = (
    "lookups", "matched", "missed", "missed_shape", "missed_format",
    "missed_hd_a4_font_atlas", "missed_too_big", "missed_no_picture",
    "requested_pictures", "used_pictures", "skipped_hd_a4_font_atlas",
    "duplicate_files", "other_format_files", "oversize_pictures", "flipped_pictures",
)
PACK_FIELDS = ("pictures", "duplicate_files", "other_format_files", "oversize_pictures", "flipped_pictures")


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
    if not path:
        return lookups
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


def parse_runtime_report(path):
    """Parse the runtime schema-1 coverage report; raises ValueError when malformed."""
    values = {}
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip()
    if "schema" not in values:
        raise ValueError("the coverage report has no schema field")
    try:
        schema = int(values["schema"])
    except ValueError:
        raise ValueError("the coverage report schema is not a number")
    if schema != SUPPORTED_REPORT_SCHEMA:
        raise ValueError("unsupported coverage report schema {} (expected {})".format(schema, SUPPORTED_REPORT_SCHEMA))
    report = {"schema": schema, "pack": values.get("pack", "")}
    for field in RUNTIME_FIELDS:
        if field not in values:
            report[field] = 0
            continue
        try:
            number = int(values[field])
        except ValueError:
            raise ValueError("coverage report field '{}' is not a number: {}".format(field, values[field]))
        if number < 0:
            raise ValueError("coverage report field '{}' is negative".format(field))
        report[field] = number
    if report["missed"] == 0 and report["lookups"] > 0:
        report["missed"] = max(0, report["lookups"] - report["matched"])
    return report


def pack_facts(root):
    pictures = {}
    duplicates = 0
    oversize = 0
    other_formats = 0
    for dirpath, _, names in os.walk(root):
        for name in names:
            lower = name.lower()
            if lower.endswith((".dds", ".ktx", ".ktx2")):
                other_formats += 1
                continue
            match = NAME.search(name)
            if not match or ".norm." in lower:
                continue
            width, height = int(match.group(1)), int(match.group(2))
            if width > 8192 or height > 8192:
                oversize += 1
            key = int(match.group(3), 16)
            if key in pictures:
                duplicates += 1
            pictures[key] = True
    flip = False
    has_pack_json = False
    mapped_missing = 0
    manifest = os.path.join(root, "pack.json")
    if os.path.isfile(manifest):
        has_pack_json = True
        try:
            with open(manifest, "r", encoding="utf-8-sig") as handle:
                document = json.load(handle)
        except (OSError, ValueError):
            document = {}
        options = document.get("options") if isinstance(document, dict) else None
        if isinstance(options, dict) and options.get("flip_png_files") is True:
            flip = True
        textures = document.get("textures") if isinstance(document, dict) else None
        if isinstance(textures, dict):
            existing = set()
            for dirpath, _, names in os.walk(root):
                for name in names:
                    existing.add(name)
            for value in textures.values():
                values = value if isinstance(value, list) else [value]
                for mapped in values:
                    if not isinstance(mapped, str):
                        continue
                    base = os.path.basename(mapped.replace("\\", "/"))
                    if not base or base in (".", "..") or base not in existing:
                        mapped_missing += 1
    count = len(pictures)
    return {
        "pictures": count,
        "duplicate_files": duplicates,
        "other_format_files": other_formats,
        "oversize_pictures": oversize,
        "flipped_pictures": count if flip else 0,
        "mapped_missing_files": mapped_missing,
        "has_pack_json": has_pack_json,
    }


def health(facts, runtime):
    issues = []
    if facts["pictures"] <= 0:
        return "error", ["pack-missing"]
    if facts["duplicate_files"]:
        issues.append("duplicate-hash")
    if facts["other_format_files"]:
        issues.append("other-format")
    if facts["oversize_pictures"]:
        issues.append("oversize")
    if facts["mapped_missing_files"]:
        issues.append("mapping-missing")
    if not facts["has_pack_json"]:
        issues.append("no-pack-json")
    status = "warning" if issues else "healthy"
    if runtime is None:
        return status, issues
    if runtime["lookups"] <= 0:
        return (status if status != "healthy" else "warning"), issues + ["runtime-empty"]
    if runtime["matched"] == 0:
        return "error", issues + ["runtime-error"]
    coverage = 100.0 * runtime["matched"] / runtime["lookups"]
    if runtime["missed_shape"]:
        issues.append("miss-shape")
    if runtime["missed_format"]:
        issues.append("miss-format")
    if runtime["missed_hd_a4_font_atlas"]:
        issues.append("miss-hd-a4-font-atlas")
    if runtime["missed_too_big"]:
        issues.append("miss-too-big")
    if runtime["missed_no_picture"]:
        issues.append("miss-no-picture")
    if coverage < 75 or runtime["missed_shape"] or runtime["missed_format"] or runtime["missed_too_big"] or status == "warning":
        return "warning", issues
    return "healthy", issues


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("pack", nargs="?", help="pack folder with the original PNGs and pack.json")
    parser.add_argument("hashes", nargs="?", help="ZAKURO_TEXTURE_HASHES runtime dump (optional)")
    parser.add_argument("--report", metavar="FILE", help="ZAKURO_TEXTURE_COVERAGE schema-1 report file")
    parser.add_argument("--write-pack-json", metavar="PATH", help="write a pack.json with runtime hash mappings")
    parser.add_argument("--json", action="store_true", help="print one machine-readable JSON report")
    parser.add_argument("--self-test", action="store_true", help="run the built-in fixture checks and exit")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.pack:
        parser.error("a pack folder is required (or use --self-test)")
    if not os.path.isdir(args.pack):
        print("pack directory does not exist:", args.pack, file=sys.stderr)
        return 2

    entries = pack_files(args.pack)
    facts = pack_facts(args.pack)
    runtime = None
    if args.report:
        try:
            runtime = parse_runtime_report(args.report)
        except (OSError, ValueError) as error:
            print("invalid coverage report:", error, file=sys.stderr)
            return 2
    lookups = runtime_hashes(args.hashes) if args.hashes else []
    rows = {}
    byte_hashes = {}
    for lookup in lookups:
        rows.setdefault(lookup["rows"], lookup)
        byte_hashes.setdefault(lookup["bytes"], lookup)
    by_hash = {}
    for entry in entries:
        by_hash.setdefault(entry["hash"], entry)
    matching_lookups = [lookup for lookup in lookups if lookup["rows"] in by_hash or lookup["bytes"] in by_hash]
    requested = {entry["hash"] for entry in entries if entry["hash"] in rows or entry["hash"] in byte_hashes}
    if runtime is None and lookups:
        runtime = {
            "schema": SUPPORTED_REPORT_SCHEMA,
            "source": "hash-dump",
            "lookups": len(lookups),
            "matched": len(matching_lookups),
            "missed": len(lookups) - len(matching_lookups),
            "missed_shape": 0,
            "missed_format": 0,
            "missed_hd_a4_font_atlas": 0,
            "missed_too_big": 0,
            "missed_no_picture": len(lookups) - len(matching_lookups),
            "requested_pictures": len(requested),
            "used_pictures": len(matching_lookups),
            "skipped_hd_a4_font_atlas": 0,
            "duplicate_files": facts["duplicate_files"],
            "other_format_files": facts["other_format_files"],
            "oversize_pictures": facts["oversize_pictures"],
            "flipped_pictures": facts["flipped_pictures"],
        }
    status, issues = health(facts, runtime)
    if args.json:
        document = {
            "schema": SUPPORTED_REPORT_SCHEMA,
            "tool": "texture_pack_coverage.py",
            "pack": os.path.abspath(args.pack),
            "pictures": facts["pictures"],
            "duplicateFiles": facts["duplicate_files"],
            "otherFormatFiles": facts["other_format_files"],
            "oversizePictures": facts["oversize_pictures"],
            "flippedPictures": facts["flipped_pictures"],
            "mappedMissingFiles": facts["mapped_missing_files"],
            "hasPackJson": facts["has_pack_json"],
            "runtime": runtime,
            "coverage": {
                "health": status,
                "issues": issues,
                "matched": 0 if runtime is None else runtime["matched"],
                "lookups": 0 if runtime is None else runtime["lookups"],
                "percent": 0.0 if runtime is None or runtime["lookups"] <= 0 else round(100.0 * runtime["matched"] / runtime["lookups"], 1),
                "mappingPercent": 0.0 if runtime is None or runtime["requested_pictures"] <= 0 else round(100.0 * runtime["used_pictures"] / runtime["requested_pictures"], 1),
            },
        }
        print(json.dumps(document, indent=2, sort_keys=True))
        return 0 if status != "error" else 3

    if not entries:
        print("no tex1_<w>x<h>_<hash>_<fmt>.png pictures in", args.pack, file=sys.stderr)
        return 2
    print("pack: {} tex1 pictures".format(len(entries)))
    if lookups:
        print("runtime dump: {} unique texture hashes".format(len(lookups)))
        print("pack pictures present in the dump: {} rows, {} bytes, {} either".format(
            len([entry for entry in entries if entry["hash"] in rows]),
            len([entry for entry in entries if entry["hash"] in byte_hashes]),
            len(requested)))
        print("runtime lookups that match a pack picture: {} of {}".format(len(matching_lookups), len(lookups)))
        pack_present_lookups = [lookup for lookup in lookups if lookup["rows"] in by_hash or lookup["bytes"] in by_hash]
        if pack_present_lookups:
            print("mapping coverage of pack-present lookups: {:.1f}%".format(100.0 * len(matching_lookups) / len(pack_present_lookups)))
        else:
            print("mapping coverage: no runtime lookup requests a pack picture in this dump")
        print("pack pictures not requested by this dump: {} (their hash is absent, not mismatched)".format(
            len([entry for entry in entries if entry["hash"] not in rows and entry["hash"] not in byte_hashes])))
    if runtime is not None:
        print("coverage report: matched {matched} of {lookups} lookups ({percent}%), missed {missed} (shape {missed_shape}, format {missed_format}, hd-a4-font-atlas {missed_hd_a4_font_atlas}, too-big {missed_too_big}, no-picture {missed_no_picture}); {used_pictures} of {requested_pictures} requested pictures used".format(
            percent=round(100.0 * runtime["matched"] / runtime["lookups"], 1) if runtime["lookups"] else 0.0, **runtime))
    print("pack facts: {} duplicate, {} other-format, {} oversized, {} flipped; {}".format(
        facts["duplicate_files"], facts["other_format_files"], facts["oversize_pictures"], facts["flipped_pictures"],
        "pack.json present" if facts["has_pack_json"] else "no pack.json"))
    print("coverage health: {} ({})".format(status, ", ".join(issues) if issues else "no findings"))

    if args.write_pack_json:
        try:
            with open(os.path.join(args.pack, "pack.json"), "r", encoding="utf-8") as old:
                document = json.load(old)
        except (OSError, ValueError):
            document = {"options": {"use_new_hash": False, "flip_png_files": False}}
        document.setdefault("textures", {})
        mapped = 0
        for entry in entries:
            runtime_match = rows.get(entry["hash"])
            if runtime_match is None:
                runtime_match = byte_hashes.get(entry["hash"])
            if runtime_match is None:
                continue
            key = "{:016X}".format(runtime_match["rows"])
            if key not in document["textures"]:
                document["textures"][key] = entry["file"]
                mapped += 1
        with open(args.write_pack_json, "w", encoding="utf-8") as out:
            json.dump(document, out, ensure_ascii=False, indent=2, sort_keys=True)
            out.write("\n")
        print("wrote {} pack.json mappings to {}".format(mapped, args.write_pack_json))
    return 0 if status != "error" else 3


def self_test():
    checks = 0
    failures = 0

    def expect(name, condition, detail=""):
        nonlocal checks, failures
        checks += 1
        if condition:
            print("PASS  " + name)
        else:
            failures += 1
            print("FAIL  " + name + (": " + detail if detail else ""))

    with tempfile.TemporaryDirectory() as work:
        report_path = os.path.join(work, "coverage.txt")
        with open(report_path, "w", encoding="utf-8") as handle:
            handle.write("# schema 1 fixture\nschema=1\npack=/p\npictures=430\nlookups=1024\nmatched=876\nmissed=148\n"
                         "missed_shape=3\nmissed_format=2\nmissed_hd_a4_font_atlas=8\nmissed_too_big=1\nmissed_no_picture=134\n"
                         "requested_pictures=400\nused_pictures=320\nskipped_hd_a4_font_atlas=8\nduplicate_files=5\nother_format_files=3\n"
                         "oversize_pictures=0\nflipped_pictures=430\n")
        report = parse_runtime_report(report_path)
        expect("parses schema-1 report", report["matched"] == 876 and report["missed_no_picture"] == 134)
        expect("report percent", round(100.0 * report["matched"] / report["lookups"], 1) == 85.5)

        pack = os.path.join(work, "pack")
        os.makedirs(pack)
        with open(os.path.join(pack, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), "wb") as handle:
            handle.write(b"not-a-real-png")  # pack facts use names only
        with open(os.path.join(pack, "tex1_8x8_AAAAAAAAAAAAAAAA_1.png"), "wb") as handle:
            handle.write(b"duplicate hash")
        with open(os.path.join(pack, "tex1_9000x8_BBBBBBBBBBBBBBBB_0.png"), "wb") as handle:
            handle.write(b"oversized name")
        with open(os.path.join(pack, "legacy.dds"), "wb") as handle:
            handle.write(b"dds")
        with open(os.path.join(pack, "pack.json"), "w", encoding="utf-8") as handle:
            json.dump({"options": {"flip_png_files": True},
                       "textures": {"0x01": "tex1_8x8_AAAAAAAAAAAAAAAA_0.png", "0x02": "missing.png"}}, handle)
        facts = pack_facts(pack)
        expect("pack duplicate detected", facts["duplicate_files"] == 1, json.dumps(facts))
        expect("pack other format detected", facts["other_format_files"] == 1)
        expect("pack oversize detected", facts["oversize_pictures"] == 1)
        expect("pack flipped count", facts["flipped_pictures"] == 2)
        expect("pack mapping missing detected", facts["mapped_missing_files"] == 1)
        status, issues = health(facts, None)
        expect("pack-only health warns", status == "warning" and "mapping-missing" in issues, json.dumps(issues))
        healthy, _ = health({"pictures": 1, "duplicate_files": 0, "other_format_files": 0, "oversize_pictures": 0,
                             "flipped_pictures": 0, "mapped_missing_files": 0, "has_pack_json": True}, report)
        expect("runtime health warns on shape misses", healthy == "warning")
        good = {"lookups": 100, "matched": 95, "missed": 5, "missed_shape": 0, "missed_format": 0,
                "missed_hd_a4_font_atlas": 0, "missed_too_big": 0, "missed_no_picture": 5,
                "requested_pictures": 50, "used_pictures": 48, "skipped_hd_a4_font_atlas": 0}
        expect("healthy runtime coverage", health({"pictures": 10, "duplicate_files": 0, "other_format_files": 0,
                                                   "oversize_pictures": 0, "flipped_pictures": 0,
                                                   "mapped_missing_files": 0, "has_pack_json": True}, good)[0] == "healthy")
        bad = dict(good, matched=0, missed=100)
        expect("no runtime match is an error", health({"pictures": 10, "duplicate_files": 0, "other_format_files": 0,
                                                       "oversize_pictures": 0, "flipped_pictures": 0,
                                                       "mapped_missing_files": 0, "has_pack_json": True}, bad)[0] == "error")
    print("texture-coverage-selfcheck: {} checks, {} failure(s)".format(checks, failures))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
