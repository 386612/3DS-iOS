#!/usr/bin/env bash
# triage-selfcheck.sh - host checks for scripts/triage/crash-triage.py.
#
# Uses only synthetic text fixtures (no ROM, no game picture, no key): parses a
# historical title-side FS fatal, proves the archive is text-only and redacted,
# and checks the privacy rules against a synthetic log full of identifiers.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PY="$ROOT/scripts/triage/crash-triage.py"
FIX="$ROOT/scripts/triage/fixtures"
TMP="$(mktemp -d /tmp/3ds2apple-triage.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

test -x "$PY" || { echo "missing executable $PY" >&2; exit 1; }
mkdir -p "$TMP/inputs"
cp "$FIX/retail-title-fatal.txt" "$FIX/retail-title-diagnostics.txt" "$TMP/inputs/"
# these must never be read: only allow-listed text files are inputs
printf '\x89PNG\r\n\x1a\nnot a real picture' > "$TMP/inputs/screenshot.png"
printf 'CIA\x00not a real ROM' > "$TMP/inputs/game.cia"

python3 "$PY" --input "$TMP/inputs" --out "$TMP/base" --archive "$TMP/base/report.tar.gz" --json > "$TMP/base.json"

python3 - "$TMP/base.json" "$TMP/base/report.tar.gz" <<'PY'
import json, sys, tarfile
report = json.load(open(sys.argv[1], encoding="utf-8"))
archive = sys.argv[2]
assert report["schemaVersion"] == 1, report.get("schemaVersion")
assert report["classification"]["primary"] == "FS/HLE", report["classification"]
categories = {c["category"] for c in report["classification"]["categories"]}
assert "ROM/user data" in categories, categories
fatal = report["fatalities"][0]
assert fatal["resultHex"] == "0xE0C04702", fatal
assert fatal["pcHex"] == "0x00499CB4", fatal
assert fatal["moduleName"] == "FS", fatal
assert fatal["descriptionName"] == "UnexpectedFileOrDirectory", fatal
assert report["diagnostics"]["aot_percent"] == "100.00", report["diagnostics"]
assert report["diagnostics"]["aot_pack"] == "<redacted>", report["diagnostics"]["aot_pack"]
assert report["inputs"]["skippedNonText"] == {".png": 1, ".cia": 1}, report["inputs"]
with tarfile.open(archive) as tar:
    names = tar.getnames()
    assert "triage.json" in names and "SUMMARY.md" in names, names
    assert all(name.endswith((".json", ".md", ".log", ".txt")) for name in names), names
    assert not any(name.lower().endswith((".png", ".cia", ".rom", ".3ds")) for name in names), names
print("historical FS fatal + archive checks PASS")
PY

python3 "$PY" --input "$FIX/private-data.txt" --out "$TMP/private" --archive "$TMP/private/report.tar.gz" --json > "$TMP/private.json"

python3 - "$TMP/private" "$TMP/private/report.tar.gz" "$TMP/private.json" <<'PY'
import json, re, sys, tarfile
report = json.load(open(sys.argv[3], encoding="utf-8"))
text = ""
with tarfile.open(sys.argv[2]) as tar:
    for member in tar.getmembers():
        if member.isfile():
            text += tar.extractfile(member).read().decode("utf-8", "replace") + "\n"
leaks = [
    "alice", "/Users/", r"C:\Users", "AA:BB", "alice@example.com", "00008030",
    "rom_path=/Users", "username=Alice", "Authorization: Bearer", "hunter2",
    "Secret Game.cia", "screenshot with game", "Alice", "game.png",
]
lowered = text.lower()
for leak in leaks:
    assert leak.lower() not in lowered, "privacy leak: " + leak
assert report["privacy"]["redactionCounts"], report["privacy"]
assert report["fatalities"][0]["resultHex"] == "0xE0C04702"
assert report["inputs"]["skippedNonText"] == {}, report["inputs"]
print("privacy redaction checks PASS")
PY

# an Apple .ips jetsam report classifies as memory
python3 "$PY" --input "$FIX/retail-title-jetsam.ips" --out "$TMP/jetsam" --no-archive --json > "$TMP/jetsam.json"
python3 - "$TMP/jetsam.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1], encoding="utf-8"))
assert report["classification"]["primary"] == "memory/jetsam", report["classification"]
assert report["fatalities"][0]["isJetsam"] is True, report["fatalities"]
print("jetsam classification PASS")
PY

# a report with no inputs is a usage error, not an empty archive
if python3 "$PY" --no-archive >/dev/null 2>&1; then
  echo "expected no-input run to fail" >&2
  exit 1
fi

echo "PASS triage-selfcheck"
