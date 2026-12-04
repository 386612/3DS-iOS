# Shared compatibility / crash fields (QA matrix and host triage)

These are the field names the QA compatibility matrix (task-133) and the host
crash triage (scripts/triage/crash-triage.py) agree on. Values come from the
app's diagnostics export unless the source says otherwise. The triage archive
uses exactly these names in triage.json; the QA matrix should use them as its
column/JSON keys so one report can be compared with another.

## Session and identity

| Field | Source | Notes |
|---|---|---|
| app | diagnostics app | shell version/build |
| package_version | diagnostics package_version | package label (0.5.1, beta labels) |
| device_identifier | diagnostics device_identifier | model code (iPhone10,3); the app already omits the real device name/UDID |
| device_model_code | diagnostics device_model_code | same model code from sysctl |
| ios_build | diagnostics ios_build | iOS build string |
| gpu_name | diagnostics gpu_name | Metal device name |
| date | diagnostics date | report time |
| game | diagnostics game | title name and 16-hex title id (internal evidence; do not put commercial names in public text) |
| single_game_build | diagnostics single_game_build | 1 for an exported single-game IPA |

## Compatibility matrix row (task-133)

| Field | Type | Notes |
|---|---|---|
| title_id | 16-hex string | base title id; also in game |
| build_source | commit/tag + pack SHA-256 | which shell/GamePack produced the row |
| rom_source | base / base+update / base+DLC | never store a ROM path or content |
| launch | PASS / FAIL / NA | title reaches its first frame |
| aot_fallbacks | integer | diagnostics aot_fallbacks; expected 0 |
| aot_interpreted_percent | float | diagnostics aot_interpreted_percent; expected 0.00 |
| in_game | PASS / FAIL / NA | gameplay/scene evidence |
| audio | PASS / FAIL / NA | audio path evidence |
| save | PASS / FAIL / NA | save write/read evidence |
| update | PASS / FAIL / NA | decrypted update attached and used |
| dlc | PASS / FAIL / NA | decrypted DLC attached and read |
| long_run.fps | float | diagnostics fps at the end of the 3-5 minute run |
| long_run.memory_warnings | integer | diagnostics memory_warnings |
| long_run.thermal_state | normal / warm / hot / unknown | device-side; not in the app diagnostics export, record from the OS/QA notes |
| jetsam | none / reason | .ips termination reason when the process was killed |
| verdict | PASS / FAIL / NA | matrix row verdict |
| evidence | list of triage filenames | summaries/archives, never ROM or game pictures |

## AOT and GamePack

| Field | Source | Notes |
|---|---|---|
| aot | diagnostics aot | linked/active, interpreting, interpreter shell |
| aot_diagnostics | diagnostics aot_diagnostics | linked/interpreted detail |
| aot_linked_code | diagnostics aot_linked_code | 1 when linked code was accepted |
| aot_recompiled | diagnostics aot_recompiled | 1 when the recompiled lib loaded |
| aot_recompiled_status | diagnostics aot_recompiled_status | why a fallback happened |
| aot_percent | diagnostics aot_percent | AOT coverage |
| aot_interpreted_percent | diagnostics aot_interpreted_percent | interpreted share |
| aot_fallbacks | diagnostics aot_fallbacks | instruction fallbacks count |
| aot_pack | diagnostics aot_pack | GamePack path; redact before sharing |

## Presentation, GPU and performance

| Field | Source | Notes |
|---|---|---|
| display | diagnostics display | metalDirect / software / readback |
| hardware | diagnostics hardware | renderer/present status |
| metal_moltenvk_embedded | diagnostics metal_moltenvk_embedded | 1 when MoltenVK is embedded |
| renderer_software | diagnostics renderer_software | 1 when the renderer fell back to software |
| screen_layout | diagnostics screen_layout | layout name |
| screen_direction | diagnostics screen_direction | automatic/portrait/landscape |
| rotate_screen_clockwise | diagnostics rotate_screen_clockwise | 0/1 |
| render_scale | diagnostics render_scale | effective scale |
| fps | diagnostics fps | current frames per second |
| frames | diagnostics frames | frames drawn this run |
| last_result | diagnostics last_result | last frame result code |
| timing_ms_run | diagnostics timing_ms_run | avg/max/last ms |
| timing_ms_run_gpu | diagnostics timing_ms_run_gpu | host GPU time avg/max/last |
| timing_ms_interval | diagnostics timing_ms_interval | frame interval avg/max/last |
| frame_budget_ms / frame_budget_used_pct | diagnostics | 60 Hz budget |
| frame_pause_count / frame_pause_ms_total | diagnostics | excluded pause time |
| memory_warnings | diagnostics memory_warnings | low-memory warnings this run |
| background_suspended / background_snapshot | diagnostics | background recovery |

## Fatal report

| Field | Source | Notes |
|---|---|---|
| fatalities | triage.json | list; a device log may carry one or more |
| fatalities[].kind | triage | title-fatal / fatal-summary / prefetch-abort / apple-crash-report |
| fatalities[].rawType | runtime err:f | generic/corrupted/card removed/CPU exception/result failure/logged |
| fatalities[].typeCode | runtime | 0..5 |
| fatalities[].resultHex | runtime | e.g. 0xE0C04702 |
| fatalities[].module / moduleName | triage | result module bits 10..15; 0x11 = FS |
| fatalities[].description / descriptionName | triage | result description bits 0..9; FS names mapped |
| fatalities[].pcHex | runtime | fault pc |
| fatalities[].process | runtime | process id |
| fatalities[].rev | runtime | err:f revision |
| fatalities[].message | runtime | optional message for non-CPU-exception types |
| fatalities[].exceptionType / fault / registers | runtime | CPU exception detail |
| fatalities[].terminationReason / isJetsam | .ips | Apple crash/jetsam report |
| classification.primary | triage | AOT/GamePack, FS/HLE, GPU/Metal, memory/jetsam, input, timing/race, ROM/user data, UNKNOWN |
| classification.categories | triage | ranked category, score, confidence, evidence |
| classification.nextSteps | triage | host reproduction recipe for this classification |

## Redaction contract

A matrix row or triage archive may carry title id/name and settings, but never a
ROM/CIA/DLC content or path, key, BIOS, UDID, serial, Apple ID, email, MAC/IP,
screenshot or signed IPA/GamePack. The triage script removes those before
writing; QA should apply the same rule to matrix evidence (use a title id or a
private label, not a commercial title name in public text).
