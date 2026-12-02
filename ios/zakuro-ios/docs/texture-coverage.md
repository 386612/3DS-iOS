# Texture pack coverage diagnostics (patch 0029)

> 0.4.1 · the runtime's side of the texture pack coverage report, for the
> launcher's coverage tool (T-D2) and for device diagnostics. Runtime code:
> `crates/zakuro-gpu/src/pack.rs` (patch
> `ios/zakuro-ios/patches/0029-texture-pack-coverage.patch`). Report-only: it
> does not change which pictures replace which textures (the 0023–0026
> fallbacks and the 0025 HD A4/font policy are untouched).

## Switches

All are read once, before a title's first texture lookup, like the other
`ZAKURO_TEXTURE_*` switches (set them in the app's environment / Xcode scheme
before the load; the shell's diagnostic profiles do the same for
`ZAKURO_TEXTURE_HASHES`):

| Variable | Meaning |
|---|---|
| `ZAKURO_TEXTURE_COVERAGE=<file>` | Write the coverage report (schema 1) to `<file>`: a checkpoint every 256 texture lookups and once when the pack is dropped (title exit / system destroy). Also logs the one-line summary at those points. Unset = no report, and only the unchanged every-256-lookups `texture pack: matched …` line is logged. |
| `ZAKURO_TEXTURE_COVERAGE_SAMPLES=<n>` | How many sample miss lines per miss reason the log carries, default 4, `0` for none. Only read when `ZAKURO_TEXTURE_COVERAGE` is set. |

`ZAKURO_TEXTURE_HASHES=<file>` (the per-texture hash dump the launcher's
`texture_pack_coverage.py` already reads) is unchanged and independent; the
coverage report complements it: the dump lists every texture the title asked
for, the coverage report classifies why the pack did or did not replace them.

## Report file (schema 1)

Stable `field=value` lines, one per line, `#` comment lines at the top. The
first field is `schema=1`; unknown fields are added only in a later schema.

| Field | Meaning |
|---|---|
| `schema` | `1` |
| `pack` | The pack folder the report is about |
| `pictures` | Distinct pictures in the pack (one per hash; files left out as duplicates are not counted) |
| `lookups` | Texture lookups the runtime made (a texture decode, not a frame; the texture cache means a texture usually counts once, again after it is rewritten/evicted) |
| `matched` | Lookups a picture replaced |
| `missed` | Lookups that found no usable picture |
| `missed_shape` | The hash matched a picture whose **name size** is not the texture's size (patch 0023's name check) |
| `missed_format` | The hash matched a picture whose **name format** is not the texture's format |
| `missed_hd_a4_font_atlas` | The hash matched an **HD A4/font atlas**, deliberately left as the game's own texture (patch 0025 policy) |
| `missed_too_big` | The texture itself is past what a pack picture may replace (side over 8192, or base picture over the 16 MiB `MAX_PICTURE_BYTES`) |
| `missed_no_picture` | No pack picture's hash is the texture's, in either hashing mode or over all the texture bytes |
| `requested_pictures` | Distinct pack pictures whose hash matched a requested texture, whether or not the name check let them replace it |
| `used_pictures` | Distinct pack pictures actually drawn |
| `skipped_hd_a4_font_atlas` | Distinct HD A4/font atlases kept original (the set behind `missed_hd_a4_font_atlas`; a picture can be skipped and requested repeatedly, so the counts can differ) |
| `duplicate_files` | Pack files left out at open for another file of the same hash |
| `other_format_files` | DDS/KTX files left out at open (Zakuro reads PNG only) |
| `oversize_pictures` | Pack pictures whose name says a side over 8192 (they would fail to decode; counted at open) |
| `flipped_pictures` | Pictures stored bottom-up and flipped on load (`pack.json` `flip_png_files: true`) |

Example:

```text
# zakuro texture pack coverage, schema 1
schema=1
pack=/…/Documents/data/0004000000055E00/mods/0004000000055E00/textures
pictures=430
lookups=1024
matched=876
missed=148
missed_shape=3
missed_format=2
missed_hd_a4_font_atlas=8
missed_too_big=1
missed_no_picture=134
requested_pictures=400
used_pictures=320
skipped_hd_a4_font_atlas=8
duplicate_files=5
other_format_files=3
oversize_pictures=0
flipped_pictures=430
```

The one-line summary logged at the same checkpoints reads:

```text
texture pack coverage: matched 876 of 1024 lookups (85.5%), missed 148 (shape 3, format 2, hd-a4-font-atlas 8, too-big 1, no-picture 134); 320 of 400 requested pictures used, 8 skipped HD A4/font atlases, 430 pictures in the pack
```

and sample lines (when enabled) name the category, the texture and the hashes
that were tried:

```text
texture pack coverage: miss (no-picture) for a 256x128 Rgba8 texture, candidate hashes [0x…, 0x…]
```

## Mapping to the launcher tool's output

`launcher/windows/tools/texture_pack_coverage.py` reads the
`ZAKURO_TEXTURE_HASHES` dump and prints (its vocabulary is the one the fields
above follow):

| Tool line | Report fields |
|---|---|
| `pack: N tex1 pictures` | `pictures` (the tool counts a duplicate file too; the runtime counts one picture per hash) |
| `runtime dump: N unique texture hashes` | `lookups` (the dump holds distinct hashes; the runtime counts lookups) |
| `runtime lookups that match a pack picture: A of B` | `matched` / `lookups` |
| `mapping coverage of pack-present lookups: P%` | `matched` / `requested_pictures` (the pack's own mapping coverage) |
| `pack pictures not requested by this dump: N` | `pictures` − `requested_pictures` (with `requested_pictures` counted per hash, as the tool does) |

The tool can also consume the report file directly (pull it from the device,
or capture it from the app's data directory) and use `matched`/`missed` plus the
`missed_*` fields for its health/error column, without re-reading the hash dump.

## Why the miss list has no "hash algorithm", "new hash" or "flip" field

- **Hash algorithm / new hash**: the lookup already tries the pack's
  `use_new_hash` mode, the other Citra mode, and a hash over all the texture
  bytes including mip levels (patch 0023/0024 behavior), so a pack made with
  either hash still matches. A miss is therefore a texture whose hashes are in
  none of those modes: `missed_no_picture` is where a genuinely new/unknown hash
  lands, and the sample lines print the candidate hashes to compare with the
  dump/launcher tool.
- **flip**: `flip_png_files` is picture orientation, not a hash mode; a wrong
  setting makes a replaced picture look wrong, it does not cause a miss.
  `flipped_pictures` reports the setting the pack declares so a visual mismatch
  can be attributed to it.
- HD A4/font atlas, size, format, too-big and duplicates each have their own
  field above.

## Fallbacks unchanged (0023–0026)

Patch 0029 is report-only, so no A/B run is needed for the replacement
semantics: the same picture is chosen for the same texture (`find`'s
`found`, the candidate hashes of patch 0023/0024 and the name-size/format
checks are untouched), the 0025 HD A4/font skip still keeps the game's
texture, and the 0026 flip handling is untouched. The only additions are a
local miss classification, the miss counters (a few atomics on the miss path)
and the report/sample logging that the switch gates. Nothing the switch does
is conditional inside the selection path; it only decides whether the numbers
are logged and written.

## Cost

The reason counters are a handful of atomics on the **miss** path only (a
texture decode, where hashing dominates); the default (no
`ZAKURO_TEXTURE_COVERAGE`) path is unchanged: no extra logging, no report
write, no sample lines. The report write is a small text file at the 256-lookup
checkpoints and at pack drop, never per frame.

## Tests

`cargo test -p zakuro-gpu pack` (host, synthetic PNG fixtures, no game
textures): the existing patch 0023–0026 tests now also assert the coverage
report's fields, plus new tests for the pack facts (duplicates, DDS/KTX,
oversized names, flips), the too-big classification and the sample limit. The
report is only written when the switch is set, so the tests read
`Pack::coverage_report()`/`coverage_summary()` directly.
