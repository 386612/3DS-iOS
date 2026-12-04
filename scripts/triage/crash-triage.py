#!/usr/bin/env python3
"""Host-side crash / compatibility triage archive.

Collects the text a user or QA can share (app log, diagnostics export, Apple
crash report, syslog capture), redacts device/user/ROM identifiers, parses the
fatal report and the diagnostics fields, classifies the failure and writes a
small archive with a reproducible next-step recipe.

Usage:
  python3 scripts/triage/crash-triage.py --input FILE_OR_DIR [...] --out DIR
  python3 scripts/triage/crash-triage.py --input ... --no-archive --json
  python3 scripts/triage/crash-triage.py --input ... --archive report.tar.gz

The archive never contains ROMs, game pictures, keys, BIOS files, IPAs, packs,
user font/amiibo data or screenshots: only allow-listed text files are read and
they are redacted before writing. The original inputs are never modified.

Exit codes: 0 report written, 1 usage/io error, 2 no usable text input.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import hashlib
import json
import os
import re
import sys
import tarfile
import tempfile
from collections import Counter, OrderedDict

SCHEMA_VERSION = 1
MAX_FILE_BYTES = 8 * 1024 * 1024
MAX_TOTAL_BYTES = 64 * 1024 * 1024
TEXT_EXTS = {".log", ".txt", ".json", ".ips", ".md", ".csv", ".yaml", ".yml", ".crash", ".panic", ".diag"}

# diagnostics keys a maintainer needs first; the full sanitized file is archived
SUMMARY_FIELDS = OrderedDict([
    ("date", "session date"),
    ("app", "app version and build"),
    ("package_version", "package label"),
    ("device", "device model and iOS"),
    ("device_identifier", "device model code"),
    ("device_model_code", "device model code"),
    ("ios_build", "iOS build"),
    ("gpu_name", "GPU name"),
    ("phase", "app phase"),
    ("game", "game title and title id"),
    ("single_game_build", "single-game IPA"),
    ("memory_warnings", "low-memory warnings this run"),
    ("aot", "AOT status"),
    ("aot_diagnostics", "AOT diagnostics"),
    ("aot_percent", "AOT coverage"),
    ("aot_interpreted_percent", "interpreted share"),
    ("aot_fallbacks", "AOT fallbacks"),
    ("aot_pack", "GamePack path (redacted)"),
    ("aot_recompiled", "recompiled AOT lib"),
    ("aot_recompiled_status", "recompiled status"),
    ("metal_moltenvk_embedded", "embedded MoltenVK"),
    ("display", "display path"),
    ("hardware", "GPU/presenter status"),
    ("fps", "frames per second"),
    ("frames", "frames drawn"),
    ("last_result", "last frame result"),
    ("timing_ms_run", "run frame ms avg/max/last"),
    ("timing_ms_run_gpu", "host GPU ms"),
    ("timing_ms_interval", "frame interval ms"),
    ("screen_layout", "screen layout"),
    ("render_scale", "render scale"),
    ("screen_direction", "screen direction"),
    ("rotate_screen_clockwise", "rotation"),
    ("region", "console region"),
    ("country", "console country"),
    ("console_language", "console language"),
    ("new3ds_mode", "New 3DS mode"),
    ("shared_font", "shared font line"),
    ("shared_font_block", "user shared font"),
    ("log_flush", "flush log per line"),
])

SENSITIVE_KEYS = {
    "username", "mac_address", "console_id", "serial", "serial_number", "udid",
    "device_name", "device_identifier_udid", "apple_id", "rom_path", "game_path",
    "pack_path", "pipeline_cache_dir", "shared_font_block", "docs_path",
    "rom_sha256", "sha256", "rom", "game_rom", "save_path",
}

REDACTION_RULES = [
    ("home_paths", re.compile(r"(?:/Users/|/home/|C:\\Users\\)[^\s\"']+", re.IGNORECASE)),
    ("app_data_paths", re.compile(r"/private/var/[^\s\"']*?/Documents/[^\s\"']*", re.IGNORECASE)),
    ("documents_paths", re.compile(r"Documents/(?:Games|Amiibo|Fonts|Cheats|Camera|dump|logs)/[^\s\"']*", re.IGNORECASE)),
    ("uuids", re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")),
    ("long_hex", re.compile(r"\b[0-9A-Fa-f]{24,}\b")),
    ("mac_addresses", re.compile(r"\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b")),
    ("emails", re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")),
    ("ipv4", re.compile(r"\b(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}\b")),
    ("rom_files", re.compile(r"\b[^\s\"']+\.(?:3ds|cci|cxi|ncch|cia|3dsx|romfs|exefs|sav|dsv|32a|dylib)\b", re.IGNORECASE)),
    ("image_files", re.compile(r"\b[^\s\"']+\.(?:png|jpg|jpeg|heic|gif|bmp|mp4|mov)\b", re.IGNORECASE)),
    ("device_names", re.compile(r"(?i)\b(?:device name|custom device name|hostname|computer name)\b.*$")),
    ("token_lines", re.compile(r"(?i)\b(?:authorization|bearer|cookie|password|passwd|secret|api[_-]?key|access[_-]?token)\b.*$")),
]

SENSITIVE_FIELD_RE = re.compile(
    r"(?i)(?<![A-Za-z0-9_])((?:" + "|".join(sorted(SENSITIVE_KEYS)) + r")\s*=\s*)(\"[^\"]*\"|[^\s,;]+)"
)

FS_DESCRIPTIONS = {
    0x302: "UnexpectedFileOrDirectory",
    0x070: "FileNotFound",
    0x071: "PathNotFound",
    0x0E8: "FileAlreadyExists",
    0x0E9: "DirectoryAlreadyExists",
    0x0EB: "DirectoryNotEmpty",
    0x2C0: "InvalidPath",
    0x2C2: "InvalidHandle",
    0x2C4: "NotImplemented",
}

# a 3DS result's module field lives at bits 10..15; only the modules this project
# sees often are named, everything else is reported as a hex module
MODULE_NAMES = {
    0x11: "FS",
    0x02: "common/OS",
    0x03: "OS",
    0x04: "GPU?",
    0x1A: "NFC?",
}

LOG_MARKERS = {
    "FS/HLE": [
        r"\bfs:USER\b", r"\bFSFile\b", r"\bOpenFileDirectly\b", r"\bRomFS\b",
        r"\bUnexpectedFileOrDirectory\b", r"\bPathNotFound\b", r"\bFileNotFound\b",
        r"\bFS_\w+", r"\bfs: command\b", r"\barchive\b",
    ],
    "AOT/GamePack": [
        r"\bAOT\b", r"\binterpreted\b", r"\brecompil", r"\bfallback\b",
        r"\bGamePack\b", r"\b3dsrecomp\b", r"\bzk_recompiled\b",
    ],
    "GPU/Metal": [
        r"\bMetal\b", r"\bMoltenVK\b", r"\bCAMetalLayer\b", r"\bVulkan\b",
        r"\bshader\b", r"\bpipeline\b", r"\bMTL\b", r"\bGPU\b",
        r"\btexture\b", r"\bdraw\b", r"\brender pass\b",
    ],
    "memory/jetsam": [
        r"\bjetsam\b", r"\blow memory\b", r"\bmemory pressure\b",
        r"\bmemory warning\b", r"\bterminated due to memory\b",
        r"\bbackground snapshot\b", r"\bper-process-limit\b",
    ],
    "input": [
        r"\bhid:?\b", r"\bHID\b", r"\btouch\b", r"\bkeyboard\b",
        r"\bcontroller\b", r"\binput\b",
    ],
    "timing/race": [
        r"\btimeout\b", r"\bwatchdog\b", r"\bdeadlock\b", r"\brace\b",
        r"\bsemaphore\b", r"\bstuck\b", r"\bwait\b", r"\bvsync\b",
    ],
    "ROM/user data": [
        r"\bzero tail\b", r"\btruncated\b", r"\bincomplete\b", r"\bbad dump\b",
        r"\bromfs\b", r"\bsha256\b", r"\bdecrypt", r"\bnoCrypto\b",
        r"\bRomFS can't be read\b", r"\bpartly encrypted\b", r"\bdamaged\b",
    ],
}

HOST_REPRO = {
    "FS/HLE": [
        "3ds2apple-pack packages verify   # re-hash the GamePack and its package",
        "3ds2apple-pack builds list       # package/title ids the launcher installed",
        "Run the same title on the host boot example with the same ROM/update/DLC and RUST_LOG=info;",
        "look for FS:USER/FSFile lines and the first reply that is not a success.",
        "For a decrypted dump, verify the RomFS tail is not zero-filled (romdump/check-cia) before blaming the HLE.",
    ],
    "AOT/GamePack": [
        "Compare aot_percent/aot_interpreted_percent/aot_fallbacks and aot_pack in diagnostics.",
        "3ds2apple-pack packages verify; rebuild the GamePack from the same ROM/tool revision.",
        "Host AOT run needs the matching GamePack dylib for the host ABI; otherwise compare the interpreter run.",
    ],
    "GPU/Metal": [
        "The host boot example uses the software renderer: it cannot reproduce a Metal/MoltenVK-only crash.",
        "Rebuild the shell as a GPU diagnostic IPA (scripts/build-gpu-diagnostic-ipa.sh) and A/B one profile at a time.",
        "Capture the device Metal HUD/Console message if available; compare display= and hardware= in diagnostics.",
    ],
    "memory/jetsam": [
        "Reproduce on the device for at least 3-5 minutes and watch memory_warnings, fps and timing_ms_*.",
        "Collect the .ips/jetsam reason; a per-process-limit termination is an OS memory decision, not a GPU bug.",
        "Host boot can show RSS growth in the runtime, but not iOS jetsam decisions.",
    ],
    "input": [
        "Drive the host boot example deterministically with ZAKURO_INPUT/ZAKURO_MASH_BUTTONS or ZAKURO_REPLAY.",
        "Check the input event sequence and HID state around the failure; compare a replay on the device.",
    ],
    "timing/race": [
        "Re-run the host boot with ZAKURO_CLOCK fixed and ZAKURO_REPLAY of the fatal session; run it several times.",
        "Enable RUST_LOG=trace around the failure (ZAKURO_LOG_FROM) and look for ordering/timeout evidence.",
        "Compare thread and frame timing fields; a single-device run is not enough to claim a race.",
    ],
    "ROM/user data": [
        "Re-dump/re-decrypt the user's own ROM; verify size, SHA and the RomFS tail/table (no multi-MB zero tail).",
        "3ds2apple-pack rom inspect and packages verify; check update/DLC content ids and decrypted flags.",
        "Retry with a known-good dump before filing a runtime bug.",
    ],
}


def now_iso() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def result_module(value: int) -> int:
    return (value >> 10) & 0x3F


def result_description(value: int) -> int:
    return value & 0x3FF


def result_level(value: int) -> int:
    return (value >> 30) & 0x3


def fs_description(value: int) -> str | None:
    if result_module(value) != 0x11:
        return None
    return FS_DESCRIPTIONS.get(result_description(value))


def redact_text(text: str) -> tuple[str, Counter]:
    counts = Counter()
    out = []
    for line in text.splitlines():
        sanitized = line
        for name, pattern in REDACTION_RULES:
            def repl(match):
                counts[name] += 1
                return "<redacted>"
            sanitized = pattern.sub(repl, sanitized)
        def redact_field(match):
            counts["fields"] += 1
            return match.group(1) + "<redacted>"
        sanitized = SENSITIVE_FIELD_RE.sub(redact_field, sanitized)
        out.append(sanitized)
    return "\n".join(out) + ("\n" if text.endswith("\n") else ""), counts


def read_text_file(path: str) -> str | None:
    try:
        if os.path.getsize(path) > MAX_FILE_BYTES:
            return None
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return None


def collect_inputs(paths: list[str]) -> tuple[list[tuple[str, str, str]], list[str]]:
    files: list[tuple[str, str, str]] = []
    skipped: list[str] = []
    seen: set[str] = set()
    for raw in paths:
        if os.path.isdir(raw):
            candidates = []
            for root, dirs, names in os.walk(raw):
                dirs[:] = sorted(d for d in dirs if d not in {".git", "__MACOSX"})
                for name in sorted(names):
                    candidates.append(os.path.join(root, name))
        else:
            candidates = [raw]
        for path in candidates:
            real = os.path.realpath(path)
            if real in seen:
                continue
            seen.add(real)
            ext = os.path.splitext(path)[1].lower()
            if ext not in TEXT_EXTS:
                skipped.append(ext or "<no-extension>")
                continue
            text = read_text_file(path)
            if text is None:
                skipped.append(ext or "<no-extension>")
                continue
            if "3ds2apple diagnostics" in text[:2000]:
                kind = "diagnostics"
            elif ext == ".ips" or '"bug_type"' in text[:2000]:
                kind = "apple-crash-report"
            else:
                kind = "log"
            files.append((path, kind, text))
    return files, skipped


def parse_fatals(text: str, source: str) -> list[dict]:
    lines = text.splitlines()
    fatals: list[dict] = []
    current = None
    for line in lines:
        if "the title reported a fatal error" in line:
            if current:
                fatals.append(current)
            current = {"source": source, "kind": "title-fatal", "rawType": None, "result": None,
                       "pc": None, "process": None, "rev": None, "message": None,
                       "exceptionType": None, "registers": {}}
            continue
        if current is not None:
            m = re.search(r"type\s+([A-Za-z ]+)\s*\((\d+)\)", line)
            if m:
                current["rawType"] = m.group(1).strip()
                current["typeCode"] = int(m.group(2))
                continue
            m = re.search(r"result\s+0x([0-9A-Fa-f]{8})", line)
            if m and current.get("result") is None:
                current["result"] = int(m.group(1), 16)
                continue
            m = re.search(r"\bpc\s+0x([0-9A-Fa-f]{8})", line)
            if m and current.get("pc") is None:
                current["pc"] = int(m.group(1), 16)
                continue
            m = re.search(r"\bprocess\s+0x([0-9A-Fa-f]{8})", line)
            if m and current.get("process") is None:
                current["process"] = int(m.group(1), 16)
                continue
            m = re.search(r"\brev\s+([0-9.]+)", line)
            if m and current.get("rev") is None:
                current["rev"] = m.group(1)
                continue
            m = re.search(r"exception type\s+(\d+),\s+fault\s+0x([0-9A-Fa-f]{8})", line)
            if m:
                current["exceptionType"] = int(m.group(1))
                current["fault"] = m.group(2)
                continue
            m = re.search(r"\br(\d+)\s*=\s*0x([0-9A-Fa-f]{8})", line)
            if m:
                current["registers"]["r" + m.group(1)] = m.group(2)
                continue
            m = re.search(r'message\s+"(.*)"', line)
            if m:
                current["message"] = m.group(1).strip()
                continue
            if line.strip() and not line.startswith(" ") and not line.startswith("\t"):
                fatals.append(current)
                current = None
    if current:
        fatals.append(current)
    # headless-runtime summary lines and prefetch aborts
    for line in lines:
        m = re.search(r"fatal errors:\s+(?:generic|corrupted|card removed|CPU exception|result failure|logged) error 0x([0-9A-Fa-f]{8}) at pc 0x([0-9A-Fa-f]{8})", line)
        if m:
            fatals.append({"source": source, "kind": "fatal-summary", "rawType": None,
                           "result": int(m.group(1), 16), "pc": int(m.group(2), 16)})
        m = re.search(r"branch to unmapped 0x([0-9A-Fa-f]{8}) \(lr 0x([0-9A-Fa-f]{8})\)", line)
        if m:
            fatals.append({"source": source, "kind": "prefetch-abort", "rawType": "prefetch abort",
                           "pc": int(m.group(1), 16), "lr": int(m.group(2), 16)})
        m = re.search(r"prefetch abort:\s+(.*branched to unmapped 0x([0-9A-Fa-f]{8}))", line)
        if m and not any(f.get("kind") == "prefetch-abort" and f.get("pc") == int(m.group(2), 16) for f in fatals):
            fatals.append({"source": source, "kind": "prefetch-abort", "rawType": "prefetch abort",
                           "pc": int(m.group(2), 16), "message": m.group(1)})
    for fatal in fatals:
        result = fatal.get("result")
        if isinstance(result, int):
            fatal["module"] = result_module(result)
            fatal["moduleName"] = MODULE_NAMES.get(fatal["module"], "module 0x%02X" % fatal["module"])
            fatal["description"] = result_description(result)
            fatal["level"] = result_level(result)
            fs = fs_description(result)
            if fs:
                fatal["descriptionName"] = fs
        if fatal.get("pc") is not None:
            fatal["pcHex"] = "0x%08X" % fatal["pc"]
        if fatal.get("result") is not None:
            fatal["resultHex"] = "0x%08X" % fatal["result"]
    return fatals


def parse_apple_crash(text: str, source: str) -> list[dict]:
    entries: list[dict] = []
    stripped = text.strip()
    if not stripped.startswith("{"):
        return entries
    report = None
    # .ips files may be one JSON object or two: a header object followed by the
    # crash body. Merge both shapes; fall back to the first object if the rest
    # is not valid JSON.
    try:
        report = json.loads(stripped)
    except Exception:
        lines = [line for line in stripped.splitlines() if line.strip()]
        objects = []
        for line in lines:
            try:
                objects.append(json.loads(line))
            except Exception:
                continue
        if objects:
            report = {}
            for obj in objects:
                if isinstance(obj, dict):
                    for key, value in obj.items():
                        if key == "termination" and isinstance(value, dict) and isinstance(report.get("termination"), dict):
                            report["termination"].update(value)
                        else:
                            report[key] = value
    if not isinstance(report, dict):
        return entries
    bug_type = report.get("bug_type")
    termination = report.get("termination") or {}
    reason = termination.get("reason") if isinstance(termination, dict) else None
    is_jetsam = bool(re.search(r"(?:jetsam|per-process-limit|memorystatus|frontboard)", json.dumps(termination) + " " + str(reason), re.IGNORECASE))
    entry = {"source": source, "kind": "apple-crash-report", "rawType": "Apple crash report",
             "bugType": bug_type, "terminationReason": reason,
             "exception": report.get("exception"), "isJetsam": is_jetsam}
    entries.append(entry)
    return entries


def parse_diagnostics(texts: list[str]) -> dict:
    values: dict[str, str] = {}
    for text in texts:
        for line in text.splitlines():
            m = re.match(r"^([a-z0-9_]+)=(.*)$", line)
            if m:
                values[m.group(1)] = m.group(2).strip()
    return values


def classify(fatals: list[dict], diag: dict, log_text: str, inputs_meta: list[dict]) -> dict:
    scores: Counter = Counter()
    evidence: dict[str, list[str]] = {key: [] for key in HOST_REPRO}

    def add(category: str, weight: int, reason: str) -> None:
        scores[category] += weight
        if reason not in evidence[category]:
            evidence[category].append(reason)

    for fatal in fatals:
        result = fatal.get("result")
        if isinstance(result, int):
            if fatal.get("module") == 0x11 or fs_description(result):
                name = fatal.get("descriptionName") or "FS result"
                add("FS/HLE", 90, "the title reported FS result 0x%08X (%s) at pc %s" % (result, name, fatal.get("pcHex", "?")))
                # a title-side path error can also be a broken decrypted dump; keep it
                # as a differential instead of declaring the HLE guilty
                if fatal.get("kind") == "title-fatal":
                    add("ROM/user data", 30, "a title-side FS result can be a truncated/damaged decrypted dump; verify the RomFS/data before blaming the FS HLE")
            if fatal.get("kind") == "prefetch-abort":
                add("AOT/GamePack", 25, "prefetch abort/branch to unmapped page (AOT translation or bad function pointer)")
                add("timing/race", 20, "a thread branched to an unmapped page; check the last translation/frame")
        if fatal.get("kind") == "apple-crash-report" and fatal.get("isJetsam"):
            add("memory/jetsam", 90, "Apple crash report termination reason names jetsam/per-process-limit")

    for category, patterns in LOG_MARKERS.items():
        for pattern in patterns:
            if re.search(pattern, log_text, re.IGNORECASE):
                weight = 12 if category in {"FS/HLE", "memory/jetsam"} else 7
                add(category, weight, "log contains %s" % pattern)

    def diag_float(key: str) -> float | None:
        try:
            return float(diag.get(key, ""))
        except ValueError:
            return None

    if diag.get("aot_recompiled", "1") == "0":
        add("AOT/GamePack", 40, "diagnostics say aot_recompiled=0")
    if diag.get("aot_linked_code", "1") == "0":
        add("AOT/GamePack", 20, "diagnostics say aot_linked_code=0")
    interpreted = diag_float("aot_interpreted_percent")
    if interpreted is not None and interpreted > 0.01:
        add("AOT/GamePack", 40, "diagnostics say aot_interpreted_percent=%.2f" % interpreted)
    fallbacks = diag.get("aot_fallbacks", "").strip()
    if fallbacks not in {"", "-", "0", "none"}:
        try:
            if int(fallbacks.split()[-1]) > 0:
                add("AOT/GamePack", 30, "diagnostics report AOT fallbacks: %s" % fallbacks)
        except (ValueError, IndexError):
            add("AOT/GamePack", 10, "diagnostics report AOT fallbacks: %s" % fallbacks)
    pack = diag.get("aot_pack", "").strip()
    if pack in {"", "none"}:
        add("AOT/GamePack", 20, "diagnostics show no AOT GamePack")
    if diag.get("renderer_software", "0") == "1":
        add("GPU/Metal", 15, "diagnostics say the renderer fell back to software")
    if diag.get("metal_moltenvk_embedded", "1") == "0":
        add("GPU/Metal", 20, "diagnostics say MoltenVK is not embedded")
    hardware = diag.get("hardware", "")
    if re.search(r"software|fallback|failed|not available", hardware, re.IGNORECASE):
        add("GPU/Metal", 25, "diagnostics hardware line: %s" % hardware[:160])
    memory_warnings = diag_float("memory_warnings")
    if memory_warnings is not None and memory_warnings > 0:
        add("memory/jetsam", 40, "diagnostics show memory_warnings=%s" % diag.get("memory_warnings"))
    if re.search(r"phase=loading|phase=booting", diag.get("phase", ""), re.IGNORECASE):
        add("AOT/GamePack", 5, "failure happened in %s" % diag.get("phase"))

    # keep only categories with a real signal
    ranked = [(category, score, "high" if score >= 60 else "medium" if score >= 25 else "low",
               evidence[category]) for category, score in scores.most_common() if score > 0]
    if not ranked:
        ranked = [("UNKNOWN", 0, "low", ["no known fatal result, AOT, GPU, memory, input or data marker found; attach the full log and diagnostics"])]
    primary = ranked[0][0]
    next_steps = []
    for category, score, confidence, reasons in ranked:
        next_steps.extend(HOST_REPRO.get(category, []))
    deduped = []
    for step in next_steps:
        if step not in deduped:
            deduped.append(step)
    return {
        "primary": primary,
        "confidence": ranked[0][2],
        "categories": [
            {"category": cat, "score": score, "confidence": conf, "evidence": reasons}
            for cat, score, conf, reasons in ranked
        ],
        "nextSteps": deduped,
    }


def sanitize_value(value, counts: Counter):
    if isinstance(value, str):
        sanitized, extra = redact_text(value)
        counts.update(extra)
        return sanitized.strip()
    if isinstance(value, list):
        return [sanitize_value(item, counts) for item in value]
    if isinstance(value, dict):
        return {key: sanitize_value(item, counts) for key, item in value.items()}
    return value


def build_summary(inputs_meta, diagnostics, fatals, classification, redaction_counts, skipped, outdir) -> dict:
    diag_summary = OrderedDict()
    for key in SUMMARY_FIELDS:
        if key in diagnostics:
            diag_summary[key] = sanitize_value(diagnostics[key], redaction_counts)
    session = OrderedDict()
    for key in ("date", "app", "package_version", "device", "device_identifier", "games", "phase", "memory_warnings"):
        if key in diagnostics:
            session[key] = sanitize_value(diagnostics[key], redaction_counts)
    if "game" in diagnostics:
        session["game"] = sanitize_value(diagnostics["game"], redaction_counts)
    fatals = sanitize_value(fatals, redaction_counts)
    classification = sanitize_value(classification, redaction_counts)
    return OrderedDict([
        ("schemaVersion", SCHEMA_VERSION),
        ("reportKind", "crash-triage"),
        ("generatedAt", now_iso()),
        ("inputs", {"files": len(inputs_meta), "kinds": dict(Counter(item["kind"] for item in inputs_meta)), "skippedNonText": dict(Counter(skipped))}),
        ("session", session),
        ("diagnostics", diag_summary),
        ("fatalities", fatals),
        ("classification", classification),
        ("privacy", {
            "redactionCounts": dict(sorted(redaction_counts.items())),
            "excluded": "non-text files, images, ROMs, keys, BIOS, IPA/packs and user font/amiibo data are never read or archived",
        }),
    ])


def write_report(outdir: str, report: dict, sanitized_files: list[dict]) -> tuple[str, str]:
    os.makedirs(outdir, exist_ok=True)
    triage_path = os.path.join(outdir, "triage.json")
    with open(triage_path, "w", encoding="utf-8") as handle:
        json.dump(report, handle, indent=2, sort_keys=False)
        handle.write("\n")
    summary_path = os.path.join(outdir, "SUMMARY.md")
    lines = ["# Crash / compatibility triage report", "", "generated: " + report["generatedAt"], ""]
    lines.append("## Inputs")
    lines.append("- text files: %d" % report["inputs"]["files"])
    lines.append("- kinds: %s" % json.dumps(report["inputs"]["kinds"], sort_keys=True))
    lines.append("- skipped non-text/oversize: %s" % (", ".join(report["inputs"]["skippedNonText"]) or "none"))
    lines.append("")
    lines.append("## Session")
    for key, value in report["session"].items():
        lines.append("- %s: %s" % (key, value))
    if not report["session"]:
        lines.append("- no diagnostics export recognised")
    lines.append("")
    lines.append("## Fatalities")
    if not report["fatalities"]:
        lines.append("- none parsed (attach the app log around the crash; a diagnostics-only report may not carry the fatal block)")
    for fatal in report["fatalities"]:
        details = []
        for key in ("kind", "rawType", "resultHex", "moduleName", "descriptionName", "pcHex", "process", "rev", "message", "bugType", "terminationReason"):
            if fatal.get(key) is not None:
                details.append("%s=%s" % (key, fatal[key]))
        lines.append("- " + "; ".join(details))
    lines.append("")
    lines.append("## Classification")
    lines.append("- primary: **%s** (confidence %s)" % (report["classification"]["primary"], report["classification"]["confidence"]))
    for category in report["classification"]["categories"]:
        lines.append("  - %s: score %d, %s" % (category["category"], category["score"], category["confidence"]))
        for reason in category["evidence"]:
            lines.append("    - %s" % reason)
    lines.append("")
    lines.append("## Reproduce on a host")
    for step in report["classification"]["nextSteps"]:
        lines.append("- %s" % step)
    lines.append("")
    lines.append("## Privacy")
    lines.append("- redactions: %s" % json.dumps(report["privacy"]["redactionCounts"], sort_keys=True))
    lines.append("- %s" % report["privacy"]["excluded"])
    lines.append("- the archive contains only redacted text; verify it before sharing")
    with open(summary_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    for item in sanitized_files:
        path = os.path.join(outdir, item["name"])
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(item["text"])
    return triage_path, summary_path


def make_archive(outdir: str, archive_path: str) -> None:
    # collect names before creating the archive, or an archive written inside
    # outdir would be added to itself
    names = [name for name in sorted(os.listdir(outdir))
             if os.path.isfile(os.path.join(outdir, name))
             and os.path.realpath(os.path.join(outdir, name)) != os.path.realpath(archive_path)]
    with tarfile.open(archive_path, "w:gz") as tar:
        for name in names:
            tar.add(os.path.join(outdir, name), arcname=name)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="redacted crash/compatibility triage archive")
    parser.add_argument("--input", "-i", action="append", default=[], metavar="PATH",
                        help="file or directory with app log/diagnostics/.ips text; repeatable")
    parser.add_argument("--out", default="", metavar="DIR", help="report directory (default: a temporary directory)")
    parser.add_argument("--archive", default="", metavar="FILE", help="write a .tar.gz with only redacted text")
    parser.add_argument("--no-archive", action="store_true", help="write/report only, no tar.gz")
    parser.add_argument("--json", action="store_true", help="print triage.json to stdout")
    args = parser.parse_args(argv)
    if not args.input:
        parser.print_usage(sys.stderr)
        return 1
    files, skipped = collect_inputs(args.input)
    if not files:
        print("no usable text input (allowed: %s)" % ", ".join(sorted(TEXT_EXTS)), file=sys.stderr)
        return 2
    total = sum(len(text) for _, _, text in files)
    if total > MAX_TOTAL_BYTES:
        print("input text is too large (%d bytes, limit %d)" % (total, MAX_TOTAL_BYTES), file=sys.stderr)
        return 1

    texts = [text for _, _, text in files]
    # log markers are matched only in log-like files, not in the diagnostics
    # key=value export (which legitimately mentions AOT/GPU on every healthy run)
    combined = "\n".join(text for _, kind, text in files if kind != "diagnostics")
    fatals: list[dict] = []
    for path, kind, text in files:
        if kind == "apple-crash-report":
            fatals.extend(parse_apple_crash(text, os.path.basename(path)))
        if "the title reported a fatal error" in text or "fatal errors:" in text or "prefetch abort" in text:
            fatals.extend(parse_fatals(text, os.path.basename(path)))
    diagnostics = parse_diagnostics(texts)

    sanitized_files = []
    redaction_counts: Counter = Counter()
    for index, (path, kind, text) in enumerate(files, start=1):
        sanitized, counts = redact_text(text)
        redaction_counts.update(counts)
        # second pass for anything the structured rules missed; never risk a raw UDID/path
        sanitized = re.sub(r"\b[0-9A-Fa-f]{24,}\b", "<redacted>", sanitized)
        sanitized = re.sub(r"(?:/Users/|/home/|C:\\Users\\)[^\s\"']+", "<redacted>", sanitized, flags=re.IGNORECASE)
        ext = ".log"
        if kind == "diagnostics":
            ext = ".txt"
        elif kind == "apple-crash-report":
            ext = ".ips"
        sanitized_files.append({"name": "input-%03d%s" % (index, ext), "kind": kind,
                                "text": sanitized, "source": os.path.basename(path)})

    input_meta = [{"kind": kind, "source": os.path.basename(path)} for path, kind, _ in files]
    classification = classify(fatals, diagnostics, combined, input_meta)
    report = build_summary(input_meta, diagnostics, fatals, classification, redaction_counts, skipped, args.out)
    outdir = args.out or tempfile.mkdtemp(prefix="3ds2apple-triage-")
    triage_path, summary_path = write_report(outdir, report, sanitized_files)
    archive_path = None
    if not args.no_archive:
        archive_path = args.archive or os.path.join(outdir, "triage-report.tar.gz")
        make_archive(outdir, archive_path)
        archive_size = os.path.getsize(archive_path)
        archive_sha = hashlib.sha256(open(archive_path, "rb").read()).hexdigest()
        report["archive"] = {"path": os.path.basename(archive_path), "bytes": archive_size, "sha256": archive_sha}
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=False))
    else:
        print("report: %s" % triage_path)
        print("summary: %s" % summary_path)
        if archive_path:
            print("archive: %s (%d bytes)" % (archive_path, os.path.getsize(archive_path)))
        print("primary: %s (%s)" % (report["classification"]["primary"], report["classification"]["confidence"]))
        print("fatalities: %d" % len(report["fatalities"]))
        print("redactions: %s" % json.dumps(report["privacy"]["redactionCounts"], sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
