# Crash and compatibility triage

This directory turns a user's or QA's "the game crashed / is broken" report into
a small, reproducible, redacted archive and a first classification. It is a host
tool only: it does not change the runtime, the shell, a GamePack or any input.

The companion shared field list for the QA compatibility matrix (task-133) is
[compat-fields.md](compat-fields.md).

## Quick start

~~~
python3 scripts/triage/crash-triage.py \
  --input ~/Downloads/3ds2apple-diagnostics-20261204.txt \
  --input ~/Downloads/latest.log \
  --out /tmp/triage \
  --archive /tmp/triage/report.tar.gz
~~~

- Input may be repeated. A directory is walked for allow-listed text files
  (.log/.txt/.json/.ips/.md/.csv/.yaml/.crash/.panic/.diag); images, ROMs,
  keys, BIOS, IPAs, GamePacks and user font/amiibo data are skipped by
  extension and never read.
- The report directory gets triage.json (machine data), SUMMARY.md (what to put
  in an issue), and redacted copies of the input text (input-001.log, ...).
- The optional archive contains only that directory's text files. Verify it
  once more before sharing; it must contain no screenshot.
- Results: exit 0 report written, 1 usage/io error, 2 no usable text input.
- No need for a device: the parser accepts the exported diagnostics, the app log
  from Documents/logs/latest.log (or previous.log), an iOS .ips crash report and
  a captured syslog.

## What to attach to a bug report

1. Settings -> Debug -> Export diagnostics (the .txt, includes device model,
   AOT state, renderer, timing, settings and the previous/current app log).
2. The app log file Documents/logs/latest.log (and previous.log when the crash
   killed the app before the export).
3. On a crash, the iOS .ips report from Settings -> Privacy & Security ->
   Analytics & Improvements -> Analytics Data if available.
4. Never attach the ROM, a decrypted CIA, keys, BIOS, generated C, a GamePack,
   a signed IPA/pack, or a screen recording of the game. The triage archive
   deliberately has no place for them.

The app's own diagnostics export already explains its privacy rules (no Apple
ID, UDID, serial or custom device name); the triage script adds a second pass
for paths, long identifiers, MAC/IP, email, tokens and user filenames because a
raw syslog can carry more than the curated diagnostics report.

## Fields the runtime and the app provide

### Runtime fatal report (stderr, captured in the app log)

The err:f handler logs a block when the title reports a fatal error:

~~~
timestamp [runtime] === the title reported a fatal error ===
timestamp [runtime]   type    generic (0)
timestamp [runtime]   result  0xE0C04702
timestamp [runtime]   pc      0x00499CB4
timestamp [runtime]   process 0x00000022
timestamp [runtime]   rev     0.62125
timestamp [runtime]   message "..."        (optional, non-CPU-exception types)
~~~

- type: 0 generic, 1 corrupted, 2 card removed, 3 CPU exception,
  4 result failure, 5 logged.
- CPU-exception reports add exception type, fault address and r0..r7.
- A 3DS result decodes as level = bits 30..31, module = bits 10..15,
  description = bits 0..9. Module 0x11 is FS; for example 0xE0C04702 is
  FS/UnexpectedFileOrDirectory (description 0x302) and 0xC8804470 is
  FS/FileNotFound (description 0x070).
- The runtime also logs prefetch aborts ("branch to unmapped 0x...") and the
  headless boot example prints a summary line:
  fatal errors: <type> error 0x<result> at pc 0x<pc>.

### App diagnostics export (key=value text)

The export starts with 3ds2apple diagnostics and carries the fields below; the
script keeps the ones a first triage needs and archives the rest redacted.

| Group | Keys |
|---|---|
| session | date, app, package_version, device, device_identifier, device_model_code, ios_build, screen, phase, game, single_game_build |
| AOT | aot, aot_diagnostics, aot_linked_code, aot_recompiled, aot_recompiled_status, aot_percent, aot_interpreted_percent, aot_fallbacks, aot_pack |
| renderer | metal_moltenvk_embedded, renderer_software, display, hardware, screen_layout, screen_direction, rotate_screen_clockwise, render_scale, custom_screen_layout, screen_layout_readback |
| performance | fps, frames, last_result, timing_ms_total/run/run_gpu/run_cpu/interval/present/read_top/read_bottom/cgimage/audio, frame_budget_ms, frame_budget_used_pct, frame_pause_count, frame_pause_ms_total |
| memory | memory_warnings, background_suspended, background_snapshot |
| configuration | region, country, console_language, new3ds_mode, texture_sampling, disable_right_eye, shared_font_lang, shared_font_block |
| features | amiibo, live_camera, camera_*_source, camera_*, virtual_controls_hidden, controller, controller_skin* |
| audio | audio, audio_volume, audio_muted, audio_buffer_ms |

### Log markers

The classifier also looks for the runtime's own words: FS:USER/FSFile/
OpenFileDirectly/RomFS and FS result names, AOT/interpreted/recompiled/
fallbacks/GamePack, Metal/MoltenVK/shader/pipeline/draw, jetsam/low memory/
memory pressure, HID/touch/keyboard/controller, timeout/watchdog/deadlock/
semaphore/vsync, and zero tail/truncated/incomplete/decrypt/romfs data warnings.

## Classification table

The script returns a primary category, the ranked categories with their evidence
and a confidence (high >=60, medium >=25, low below), plus host next steps. It is
a heuristic on the shared text, not a verdict: reproduce before filing.

| Category | Typical evidence | Host reproduction | First check |
|---|---|---|---|
| AOT/GamePack | aot_recompiled=0, aot_linked_code=0, interpreted share > 0.01, fallbacks > 0, no GamePack, AOT strings | Interpreter boot is possible on the host; the real AOT run needs the matching GamePack/ABI | 3ds2apple-pack packages verify; rebuild the pack from the same ROM and tool revision |
| FS/HLE | fatal result module 0x11 or FS_* names; FS:USER/FSFile/RomFS markers | Host boot with the same ROM/update/DLC and RUST_LOG=info reproduces FS handling, including title-side FS paths | Look for the first FS reply that is not success; inspect the path/archive/kind |
| GPU/Metal | Metal/MoltenVK/shader/pipeline/draw markers, software renderer fallback, missing embedded MoltenVK | The host boot uses the software renderer: it cannot reproduce Metal/MoltenVK-only failures | A/B a GPU diagnostic IPA profile; Metal HUD/Console; compare display/hardware |
| memory/jetsam | .ips termination jetsam/per-process-limit, memory warnings, low-memory messages | Host RSS growth yes; iOS jetsam decisions no | Long device run with memory_warnings/fps/timing; collect the .ips |
| input | HID/touch/keyboard/controller markers around the failure | Host boot with deterministic ZAKURO_INPUT/ZAKURO_MASH_BUTTONS/ZAKURO_REPLAY | Compare the input event sequence and a replay |
| timing/race | timeout/watchdog/deadlock/semaphore/wait/vsync, branch to unmapped page | Host boot with a fixed ZAKURO_CLOCK and a replay, several runs | Enable RUST_LOG=trace around the failure (ZAKURO_LOG_FROM) |
| ROM/user data | zero tail/truncated/incomplete/decrypt/romfs warnings, bad SHA, undecryptable update/DLC | 3ds2apple-pack rom inspect/packages verify; decrypt and verify the user's own dump | Verify the dump and the RomFS tail before blaming the runtime |
| UNKNOWN | no marker found | Collect the full log around the crash and the diagnostics export | Reply with the archive and the exact repro steps |

### Historical title-side FS fatal (validated in the self-check)

A historical retail title fatal had type generic, result 0xE0C04702 at pc
0x00499CB4 (FS/UnexpectedFileOrDirectory). The classifier puts it in FS/HLE and
also flags ROM/user data as a differential, because the follow-up showed the
decrypted dump was incomplete (zero-filled tail), not a runtime FS bug. That is
exactly why an FS result alone is never treated as an HLE bug. The fixture
scripts/triage/fixtures/retail-title-fatal.txt plus retail-title-diagnostics.txt
exercise this path, and tests/triage-selfcheck.sh asserts FS/HLE primary plus the
ROM/user-data differential.

## Host reproduction paths

### Desktop package checks (no ROM content)

From the repository root, with 3ds2apple-pack built or from a launcher Bin/:

~~~
3ds2apple-pack rom inspect <ROM>
3ds2apple-pack update inspect <decrypted update CIA>
3ds2apple-pack dlc inspect <decrypted DLC CIA>
3ds2apple-pack packages list
3ds2apple-pack packages verify          # re-hashes GamePack/package files
3ds2apple-pack builds list
~~~

These verify the files the phone got and print title ids, sizes and hashes
without copying the ROM into the report.

### Headless runtime boot (pinned Zakuro)

The crash-triage host path uses the pinned runtime's boot example, not the app
UI. Extract the pinned tarball (or reuse the checkout a build left behind) and
apply the repository patches exactly as the build does (scripts/lib/
zakuro-patches.sh or scripts/build-zakuro-ios.sh), then:

~~~
cd <zakuro checkout>
cargo build -p zakuro-core --example boot
ZAKURO_DATA=<empty dir> ZAKURO_NEW3DS=1 ZAKURO_CLOCK=3900000000000 \
  RUST_LOG=info ./target/debug/examples/boot <ROM> 300
~~~

Useful switches for a repro:

| Variable | Purpose |
|---|---|
| ZAKURO_UPDATE / ZAKURO_DLC | run with the same decrypted update/DLC the device had |
| ZAKURO_CLOCK | fixed clock, so a timed repro is repeatable |
| ZAKURO_INPUT, ZAKURO_MASH_BUTTONS, ZAKURO_MASH_UNTIL, ZAKURO_REPLAY | deterministic input to reach the failing scene |
| ZAKURO_LOG_FROM | start verbose logging only around the failure |
| ZAKURO_DUMP_AT | save screens at chosen frames (keep pictures local, never archive them) |
| ZAKURO_SHARED_FONT, ZAKURO_SHARED_FONT_CJK, ZAKURO_SHARED_FONT_LANG, ZAKURO_SHARED_FONT_BLOCK | reproduce the font/console-font configuration |
| RUST_LOG=info,zakuro_core=trace | FS/IPC/thread detail; the runtime's own zk_perf lines stay readable at info |

What the host boot can and cannot reproduce:

- Can: interpreter execution, FS/HLE, ROM/data integrity, input sequences,
  clock/update/DLC configuration, CPU-side timing and thread ordering.
- Cannot: Metal/MoltenVK driver behaviour and iOS memory-pressure jetsam; the
  host uses a software GPU. A GPU crash therefore needs a device or a GPU
  diagnostic IPA A/B.
- AOT: the interpreter run is always available; a matching GamePack dylib is
  required for the real AOT path and may not load on an arbitrary host ABI.
  Use the interpreter run to separate translation/ABI problems from HLE/data.

## Privacy and exclusions

The script:

- only reads allow-listed text extensions and skips other files by extension;
- redacts user/home paths, app Documents paths, UUID/UDID-like long hex, MAC
  addresses, IPv4, email, tokens, ROM/update/DLC/image filenames, and the values
  of username/mac_address/console_id/serial/udid/rom_path/game_path/pack_path/
  pipeline_cache_dir/shared_font_block/rom_sha256;
- removes custom device names; the diagnostics export already omits the real
  device name and UDID;
- never reads or archives images, ROMs, keys, BIOS, IPAs, GamePacks or user
  font/amiibo data, and reports skipped counts by extension only.

The archive still contains the game's title/title-id and the settings the user
chose. Check the SUMMARY.md before attaching it to a public issue; share only
the redacted archive.

## Files

- crash-triage.py - the one-command host archive/classifier.
- compat-fields.md - shared field names with the QA compatibility matrix.
- fixtures/ - synthetic text for the self-check and the historical FS fatal.
- tests/triage-selfcheck.sh - runs the parser/archive/privacy checks.
