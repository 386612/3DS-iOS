# zakuro-ios

Rust static library that embeds the [Zakuro](https://github.com/fearkov/zakuro)
3DS runtime in the iOS app. It exposes a small C ABI to Swift and can link
3dsrecomp-generated game code statically.

The 3D is drawn by Zakuro's software PICA200 by default. An optional hardware
path draws it on the host GPU through Vulkan, which on iOS is MoltenVK over
Metal, and can present the screens on the app's own `CAMetalLayer` instead of
copying them back to the CPU; the architecture, the upstream patch it needs and
the A0/A1 split are in [METAL.md](METAL.md).

## Build

This crate is built from inside a Zakuro checkout. The repository script does
the copy and patch steps:

```bash
scripts/build-zakuro-ios.sh
```

Output: `build/ios/libzakuro_ios.a` for `aarch64-apple-ios`.

For a per-game AOT build:

```bash
ZAKURO_LINKED_PROGRAM_ID=<16-hex-title-id> \
  cargo build -p zakuro-ios --release --features linked \
  --target aarch64-apple-ios
```

The linked build leaves the seven `_recomp_*` symbols undefined; they are
resolved by `libgame.a` when the app is linked. The app must link
`-lzakuro_ios` before `-lgame`.

The build disables Zakuro's optional Cranelift shader JIT: iOS does not allow
executable memory for ordinary apps.

### Hardware-rendering build (MoltenVK)

The Vulkan renderer is already compiled into `libzakuro_ios.a`; on iOS it only
needs a loadable MoltenVK and one small patch to where Zakuro looks for it. In
order:

```bash
# 1) create the local Zakuro checkout (and the plain static library); the
#    script applies ios/zakuro-ios/patches/*.patch idempotently
scripts/build-zakuro-ios.sh

# Existing checkout only: apply the patches by hand (see METAL.md §8.2).
git -C third_party/zakuro apply "$PWD/ios/zakuro-ios/patches/0001-vulkan-on-ios.patch"
git -C third_party/zakuro apply "$PWD/ios/zakuro-ios/patches/0002-pipeline-cache-save-every.patch"

# 2) build the per-game runtime: this recompiles the runtime from the patched
#    checkout (applying any missing patch again), with hardware rendering on
#    by default
ZAKURO_IOS_HARDWARE=1 scripts/build-linked-ios-lib.sh <name> --title-id <16-hex-title-id>
```

`ZAKURO_IOS_HARDWARE` accepts `1`, `on`, `true` or `yes` at compile time. It is
the A0 test-building switch: the app does not have to change code, and if no
Vulkan device can be made the loader falls back to software and logs why. Leave
it unset for release builds; the app can call `zk_set_hardware_renderer` from a
setting instead.

The built app must also contain MoltenVK (embed `MoltenVK.framework`, or link
the static library). The binary is never committed; download it into `build/`
as described in [METAL.md](METAL.md) §8.3.

### Presentation on a CAMetalLayer (A1)

The same library build serves the presented path; the presenter itself is made
at run time from the app's `UIView` (`zk_presenter_create`). A build that embeds
MoltenVK is enough: the app creates the presenter and loads through
`zk_create_presented` automatically, and falls back to `zk_create` (A0/software,
CPU readback) when the presenter cannot be made.

`ZAKURO_IOS_HARDWARE` is **not** needed for A1: `zk_create_presented` asks for
the GPU renderer itself, because the screens the renderer draws have to be the
ones the presenter shows. Setting it only affects a plain `zk_create` load, i.e.
the A0 fallback build.

The presented layer is not fixed to the console's stacked portrait layout:
`zk_presenter_set_layout` and `zk_presenter_set_orientation` arrange and turn
the screens (stacked, side by side, a single screen, or the console arrangement
rotated a quarter turn), `zk_present_layout_size` reports the drawable pixels
that shows an arrangement without letterboxing, and `zk_present_touch_map`
applies the same layout/rotation when the app maps a touch. The app's display
settings use these live while a game runs.

The app still has to embed MoltenVK; [METAL.md](METAL.md) §8.3 has the download
and packaging steps.

## Large ROMs: window cache and streaming (0.4.0)

A 2+ GiB decrypted ROM used to fail `zk_create` on iOS with ENOMEM because
`zakuro-fs` memory-mapped the whole file. `RomImage` now maps a pinned
first window of 64 MiB (or the whole file when it is small) and keeps up to
4 more 64 MiB windows in an LRU cache, all file-backed; `read_at(offset,
len)` serves ranges from the window that holds them, maps and evicts a new
window on a miss, and preads the `File` for a range that spans windows or is
bigger than one. A small ROM (up to 256 MiB) still maps whole, exactly as
before the streaming work.

What this covers:

- The pinned first window holds the NCSD/CIA headers, the NCCH/ExHeader, the
  ExeFS and the RomFS metadata; a ROM whose metadata lies past 64 MiB is
  outside this version (the loader returns an error instead of mapping more).
- Game FS reads (`FileBacking::RomImage` in
  `crates/zakuro-core/src/services/fs.rs`) call `read_at`, so file data at
  any offset works without a full map.
- At most 5 windows (320 MiB of address space) are mapped; their pages are
  file-backed and only become resident where touched. The window files, the
  cache and the eviction order are behind `Mutex`es, so `RomImage` stays
  `Send + Sync` and concurrent reads are safe.
- The ABI is unchanged; small ROMs keep the old whole-file map and behave the
  same.
- Opening a ROM bigger than the whole-map limit logs one structured line (ROM
  ... is N MiB; mapping a pinned 64 MiB metadata window and up to 4 more 64 MiB
  windows for reads), so a device log shows which path a load took.

Known limitations (recorded for the 0.4.0 window-cache phase):

- Layered mods need the whole image; for a streamed ROM `Title::lay_mods`
  logs a warning and leaves them out (the per-file Layered backing also returns
  0 for such an image).
- DLP and the desktop recompile/library paths still use `image.data()`; they
  are not adapted to streaming in this phase (DLP on a >64 MiB ROM, desktop
  recompile with layered mods).
- The first window must hold the title's metadata (64 MiB); a game that puts
  more there is outside this phase and gets an error, not a larger map.
- A read spanning two windows or longer than one window is one pread; the LRU
  holds 4 movable windows (constant `WINDOW_CACHE` in
  `crates/zakuro-fs/src/lib.rs`), no run-time tuning yet.
- A saved state stores the image reference, not its bytes, so streaming does
  not change save states.

Host verification:

    cargo test -p zakuro-fs --lib streaming
    cargo test -p zakuro-fs --lib streaming_tests::a_big_file_uses_the_window_cache -- --ignored
    cargo test -p zakuro-fs --lib streaming_tests::concurrent_reads_through_the_window_cache -- --ignored
    ZAKURO_ROM_STREAM_TEST=/path/to/a/2GiB-decrypted.cia
      cargo test -p zakuro-fs --lib streaming_tests::a_real_big_rom_opens_and_parses -- --ignored

The ignored tests cover a synthetic 384 MiB sparse file (window cache, eviction,
cross-window fallback), concurrent reads through the cache, and a real 2+ GiB
ROM opening with only its first window mapped and metadata/ExeFS parsing.
Device acceptance (a 2.2 GB ROM creates a system, AOT 0 fallback, three-game
regression) is done by Lead/QA with the next shell.

## Pipeline cache and first-run warm-up (app warm-up removed in 0.1.1)

The Vulkan renderer compiles a draw pipeline the first time a draw needs it.
On a first run (empty cache) those driver compiles can take hundreds of
milliseconds and land inside `zk_run_frame`; later runs read the same
pipelines from disk and are smooth. The repository has a small upstream patch
plus app-side behaviour that keeps the first-run cost on a loading screen:

- **Cache location.** `XDG_CACHE_HOME` is pointed at the app's Caches
  directory, so Zakuro keeps one file per title in
  `Library/Caches/zakuro/pipelines/<title-id>.bin`. The cache is regenerable
  data (iOS may purge it) and never contains game content that is not already
  part of the build.
- **Durability.** `patches/0002-pipeline-cache-save-every.patch` lowers
  Zakuro's `SAVE_EVERY` from 60 s to 5 s, so an early exit keeps most of the
  compiled pipelines; `zk_destroy` (Unload, Change ROM) also saves the cache on
  the way out. The 0.1.4 app keeps the runtime when it moves to the background
  (it only stops the loop), so the cache is written when the runtime is finally
  released or by the periodic save. The app logs the directory contents after
  `zk_destroy` so this is visible in device logs and diagnostics.
- **Warm-up (removed in 0.1.1).** The app-level "Preparing graphics" warm-up
  overlay was removed together with its Settings option; a game is revealed as
  soon as it loads. The runtime pipeline cache above still absorbs the first
  compiles of later sessions, and a pipeline first used during play compiles on
  a worker thread (async creation below) instead of a loading screen.
- **Async creation.** Zakuro already compiles new draw combinations on its
  own `shader compiler` threads and draws through a generic fallback pipeline
  meanwhile; dropping draws until a pipeline is ready is analysed in
  [METAL.md](METAL.md) §10 but is not enabled, because a skipped draw can be
  observed by a title's own framebuffer/depth readbacks and change game state.

The app-side thresholds, log lines and diagnostics fields are documented in
[METAL.md](METAL.md) §10 and [ios/app/README.md](../app/README.md).

## C ABI

`ios/ZakuroBridge.h` declares the functions used by Swift.

| Function | Purpose |
|---|---|
| `zk_create(rom, data_dir)` | Load a decrypted ROM; returns an opaque handle or NULL |
| `zk_last_error()` | Last failure on the calling thread (`zk_create`, save-state and hardware/presenter calls) |
| `zk_run_frame(system)` | Run one 3DS frame (0 completed, 1 exited, negative fault) |
| `zk_screen_width(which)` / `zk_screen_height(which)` | 400×240 upper, 320×240 lower |
| `zk_read_screen(system, which, out, cap)` | Copy RGBA8 pixels; returns full byte count |
| `zk_take_audio(system, out, cap)` | Drain interleaved stereo `i16` PCM |
| `zk_set_input(system, buttons, cx, cy, touch, tx, ty)` | Push buttons, Circle Pad and touch |
| `zk_set_cstick(system, cx, cy)` | Push the New 3DS C-stick vector that the next `zk_set_input` on the same thread carries (additive; (0, 0) releases it) |
| `zk_keyboard_pending(system)` | 1 while a title waits on the 3DS software keyboard (library applet), 0 when none is open or NULL; poll after every frame |
| `zk_keyboard_request_json(system)` | The pending request as JSON (schema 1: `hint`, `text`, `maxLength` in UTF-16 units, `buttons` left to right, `valid` rule); NULL when none. Library-owned thread-local pointer like `zk_recompiled_status`; the document is within `ZK_KEYBOARD_JSON_MAX_BYTES` |
| `zk_answer_keyboard(system, text, button)` | Answer with UTF-8 text and the button index (0 = leftmost, last confirms): `0` answered, `-1` bad handle, `-2` bad text, `-3` no request. The title continues from the frame it waited in |
| `zk_destroy(system)` | Release the runtime (and a measured saved state it did not copy) |
| `zk_save_state_size(system)` | Serialize the console once and return the saved state's byte count; the blob is kept for the copy. `0` on error |
| `zk_save_state_copy(system, out, cap)` | Copy the measured saved state, or only report its length with `out == NULL`; returns the full byte count (a short buffer is logged), `0` on error |
| `zk_save_state_discard(system)` | Release a measured saved state that will not be copied (tens of MiB) |
| `zk_load_state(system, data, length)` | Restore a saved state: `0` loaded, `-1` bad handle, `-2` bad argument, `-3` refused |
| `zk_cheats_load(system, path)` | Load a title's cheat file through the app's own path (UTF-8, the Citra/Azahar text): returns how many were loaded, `-1` bad handle, `-2` bad path, `-3` unreadable, `-4` past the limits; the enabled entries run from the next frame |
| `zk_cheats_save(system, path)` | Write the player's cheats back in the same text (`*citra_enabled` on the enabled ones) through a temporary file and a rename: `0`/`-1`/`-2`/`-3` |
| `zk_cheats_count(system)` | How many of the player's cheats the system has; `-1` for NULL |
| `zk_cheats_json(system)` | The player's cheats as JSON (schema 1: `name`, `enabled`, `lines`, `invalidLines`) within `ZK_CHEATS_JSON_MAX_BYTES`; library-owned thread-local pointer like `zk_keyboard_request_json` |
| `zk_cheats_set_enabled(system, index, enabled)` | Turn entry `index` (the JSON list order) on or off, applied from the next frame: `0`/`-1`/`-2` no such index/`-3` builtin (this build carries none) |
| `zk_presenter_create(ui_view, width, height)` | Make a Vulkan presenter for a `UIView` whose layer is a `CAMetalLayer`; returns an opaque presenter or NULL |
| `zk_presenter_resize(presenter, width, height)` | New drawable size in pixels (layout/rotation/render scale); the swapchain rebuilds on the next present |
| `zk_presenter_destroy(presenter)` | Release the presenter; destroy its systems first |
| `zk_presenter_shared_device(presenter)` | 1 when the renderer can draw on the presenter's device (no readback), 0 for upload presentation, -1 for NULL |
| `zk_presenter_set_layout(presenter, layout)` | Arrange the screens (`ZK_LAYOUT_*`: stacked, side by side, upper only, lower only, large upper, large upper with a small lower one at its upper right, hybrid — large upper left with the two small screens stacked on the right, top full width — portrait, custom — the app's own places); 0, or -1 for NULL/unknown |
| `zk_presenter_set_custom_viewports(presenter, top_x, top_y, top_w, top_h, bottom_x, bottom_y, bottom_w, bottom_h)` | The custom layout's two places as normalised layer pixels (the app aspect-fits each picture); they persist until replaced (the picture is upright unless `zk_presenter_set_custom_rotation` turns it); 1, 0 for bad rectangles, -1 for NULL |
| `zk_presenter_set_custom_rotation(presenter, rotation)` | Turn the custom layout's pictures clockwise inside their rectangles (`ZK_ORIENTATION_*`; north is the default, and a turned custom screen no longer needs the readback path); 0, or -1 for NULL/unknown |
| `zk_presenter_set_screen_swap(presenter, swap)` | Swap which screen's picture each place draws, for every layout (0 = normal, nonzero = swapped; the places stay put, so presets look as before while it is 0); both touch maps take the same flag; 0, or -1 for NULL |
| `zk_presenter_set_orientation(presenter, orientation)` | Turn the screens clockwise (`ZK_ORIENTATION_*`: north/east/south/west); 0, or -1 for NULL/unknown |
| `zk_present_layout_size(layout, orientation, out_w, out_h)` | Drawable pixels that show a layout without letterboxing (stacked 400×480 north / 480×400 east-west, side by side 720×240, large top 560×240, large top right 543×240, hybrid 578×240, top full width 400×540, …); 1, or 0 for unknown/NULL, or for custom (the app gives that layer its own size) |
| `zk_create_presented(rom, data_dir, presenter)` | `zk_create` on the presenter's device: GPU renderer requested, screens presented through the layer |
| `zk_present(system, presenter)` | Present the frame `zk_run_frame` just drew; 0 ok, 1 swapchain out of date (continue), -1 bad handle, -2 failed |
| `zk_present_mode(system, presenter)` | Presentation path of a loaded system: 0 readback, 1 GPU direct, 2 uploaded |
| `zk_present_touch_map(width, height, layout, orientation, swap, x, y, out_x, out_y)` | Normalised touch on the presented layer → lower-screen pixels (1) or not on it (0), for the presenter's layout and rotation; `swap` (`zk_presenter_set_screen_swap`'s flag, 0 = normal) maps into the place that draws the lower screen's picture (the upper one while swapped) |
| `zk_present_custom_touch_map(drawable_w, drawable_h, top_x, top_y, top_w, top_h, bottom_x, bottom_y, bottom_w, bottom_h, x, y, rotation, swap, out_x, out_y)` | Normalised touch in the custom layout's layer → lower-screen pixels (1) or not on the target rectangle (0); `rotation` (`ZK_ORIENTATION_*`) undoes the custom rotation the way `zk_present_touch_map` undoes a preset's rotation, and `swap` (`zk_presenter_set_screen_swap`'s flag) maps in the upper rectangle while the lower screen's picture is drawn there |
| `zk_linked_code()` | 1 if this build contains linked AOT code |
| `zk_linked_program_id()` | Title ID the linked code was built for |
| `zk_recompiled(system)` | 1 if the running title is executing linked code |
| `zk_hardware_probe()` | Build a Vulkan device and drop it again: `0` = the host GPU can be used, `-1` = not (reason in `zk_last_error`/stderr). Needs no ROM |
| `zk_set_hardware_renderer(enabled)` | Draw the 3D on the host GPU for the next `zk_create` (`0` = software). Process-wide; systems already loaded keep their renderer. Returns `0` |
| `zk_set_vulkan_library(path)` | Name the MoltenVK framework/dylib to load (`@executable_path/…`, `@rpath/…` or absolute); `0`, or `-1` for NULL/non-UTF-8. Call before `zk_create` |
| `zk_set_hardware_option(name, value)` | Renderer switches (`gpu_shaders`, `cpu_shaders`, `static_blend`, `float_depth`, …); NULL/empty unsets. `0`, or `-1` for an unknown name/NULL/non-UTF-8. Call before `zk_create` |
| `zk_set_render_scale(scale)` | Internal 3D render scale of the host-GPU renderer: `1`–`10` (`1` = 400×240, `10` = 4000×2400) for the next `zk_create`/`zk_create_presented`; high scales cost GPU time and memory and the app labels them as such. A loaded system keeps its scale (no run-time renderer rebuild), and the software renderer always draws at `1`×. `0`, or `-1` when the scale is outside `1..10` (setting unchanged, reason in `zk_last_error`). Call before the load |
| `zk_set_region(region)` | Console region for the next load: `0` automatic (the title's product code), `1` Japan, `2` America, `3` Europe, `4` Australia, `5` China, `6` Korea, `7` Taiwan. An explicit value is applied after the loader's product-code region, so it beats it. `0`, or `-1` outside `0..7`. Process-wide, next load; `docs/system-settings.md` |
| `zk_set_country(country)` | Country code cfg reports (`0` = automatic: 49 when the region is America, else 110; otherwise the 3DS code, e.g. 49 US / 110 UK). `0`, or `-1` outside `0..255`. Process-wide, next load |
| `zk_set_language(language)` | Console language: `0` JA, `1` EN, `2` FR, `3` DE, `4` IT, `5` ES, `6` ZH-CN, `7` KO, `8` NL, `9` PT, `10` RU, `11` ZH-TW. `0`, or `-1` outside `0..11`. Process-wide, next load |
| `zk_set_clock(millis_since_1900)` | Console clock the next load starts at, ms since 1900; negative uses the device clock (default), zero or more pins it for reproducible runs. Returns `0`. Process-wide, next load |
| `zk_set_birthday(month, day)` | Birthday cfg reports, month `1..12`, day `1..31` (default 1/1). `0`, or `-1` out of range. Process-wide, next load |
| `zk_set_texture_sampling(mode)` | Host-GPU texture sampling for the next load: `0` as the game's texture parameters ask (default), `1` nearest, `2` linear. The game's wrapping/mip levels stay and texture-pack pictures keep their own filtering (0023–0029 unchanged). `0`, or `-1` outside `0..2` |
| `zk_set_disable_right_eye(enabled)` | `1` forces 3D off as the title sees it and keeps the right eye out: the GSP top-screen right-eye buffer and stereo format bits are dropped and the 3D slider reads 0, so only the left eye shows and the presenter stays `StereoMode::Off`. A title that ignores the slider still runs its second-eye draws, but that picture is never read/shown (no per-draw right-eye skipping). `0` (default) leaves the title's 3D alone. Returns `0`. Process-wide, next load |
| `zk_set_new3ds(enabled)` | `1` makes the next load report a New 3DS (extra cores, faster clock, extra memory), `0` (default) the old 3DS. Process-wide, read at load. Returns `0` |
| `zk_set_username(name)` | The console owner's name for the next load (cfg block 0x000A0000, the console Mii, titles showing the owner): UTF-8, at most 10 UTF-16 code units. Default "Zakuro". `0`, or `-1` for NULL/non-UTF-8/too long (previous name stays, reason in `zk_last_error`) |
| `zk_set_mac(mac)` | The console MAC address for the next load (shared config page and console Mii): six hex bytes as `XX:XX:XX:XX:XX:XX`, `XX-XX-...` or 12 digits. Default `40:F4:07:00:00:01`. `0`, or `-1` for a malformed MAC (previous one stays) |
| `zk_console_id()` | Read-only console id (`uint64_t`): cfg block 0x00090000's value and the local-wireless number, 0x5A4B000000000001 in this runtime; the app only displays it |
| `zk_set_play_coins(coins)` | Play coins for the next load, `0`–`300`: written into the SharedExtdata `gamecoin.dat` titles read through fs (the console has no ptm play-coin command). `0`, or `-1` outside the range |
| `zk_set_steps_per_hour(steps)` | Steps the next load's pedometer reports for every hour, `0`–`65535`: ptm:u `GetStepHistory` per hour and `GetTotalStepCount` 24 hours of it. `0`, or `-1` outside the range |
| `zk_set_camera_frame(camera, rgba, width, height)` | One camera's picture, **live**: `0` inner, `1` outer left, `2` outer right (the console's own order is outer right/inner/outer left and the runtime maps the index). RGBA8, copied inside the call, fitted to each frame a title asks for (centre cropped); a running title reads the new frame on its next camera capture, no reload needed. Limits per camera: 1–4096 per side and at most 32 MiB RGBA. A camera never set gives black frames (no physical camera exists); NULL clears just that camera. `0`, or `-1` for a bad camera index/size (that camera's previous picture stays) |
| `zk_clear_camera_frame(camera)` | Clears one camera's picture (`0` inner, `1` outer left, `2` outer right: that camera gets black frames, live), or all three with `-1`. Returns `0`, or `-1` for an index outside `-1..2` |
| `zk_set_amiibo_path(path)` | Loads the user's own amiibo, **live**, from a 540-byte **already decrypted** bin: a full decrypted dump (amiitool `-d` / wumiibo-compatible; internal plaintext plus config pages, recognised by the page-4 magic) or a **wumiibo identity-only ("generic")** decrypted dump (540 bytes with the 0x0FE0 marker at 0x02 and just the identity block; the runtime gives it the random UID wumiibo would, appdata/settings zero). The runtime has **no keys and no decryption**: an encrypted retail dump, or any other file, is refused with a message asking for a decrypted amiibo bin and no fake tag appears. Writes a title makes stay on the in-memory tag for the session; the app's file is untouched. `0`, or `-1` (unreadable dump/wrong size/not a decrypted bin, reason in `zk_last_error`) |
| `zk_clear_amiibo()` | Removes the loaded amiibo (the next NFC scan finds none; a title that already loaded it keeps it until it goes out of range). Returns `0` |
| `zk_set_texture_packs(enabled)` | Texture packs for the next `zk_create`/`zk_create_presented` (default on; `0` turns them off). Process-wide; a loaded system keeps what it started with. The pack lives in `data_dir/mods/<title id>/textures` (Citra/Azahar layout); the loader reads nothing when the folder is absent. Returns `0` |
| `zk_set_dlc_paths(paths, count)` | The decrypted DLC CIAs the next `zk_create`/`zk_create_presented` loads with; `NULL`/`0` clears them. Process-wide, read while a system loads; a loaded system keeps the DLC it started with. Every file is checked before the loader reads it: a decrypted DLC CIA whose title id **low half** equals the base game's, holding readable RomFS contents. Encrypted files, a base game or update CIA (executable code), another game's DLC and incomplete files are refused and logged, never attached (the base game still loads). `0`, or `-1` for a NULL array with a count, a NULL/non-UTF-8/empty path, or more than 64 files (setting unchanged, reason in `zk_last_error`). DLC is data-only and never executed; `docs/dlc.md` has the contract |
| `zk_dlc_status(system)` | One line on what that handle's load attached (title id, version, path, content indexes) and every file it left out with the reason (encrypted, another game's, incomplete); a NULL handle gets a readable line. Library-owned thread-local pointer like `zk_recompiled_status`. `docs/dlc.md` has the schema |
| `zk_hardware_status(system)` | One-line renderer + present status: host GPU with scale and whether the screens go straight to the Metal layer or are read back; requested-but-fell-back, or software. A NULL handle reports the last probe. Pointer is library-owned like `zk_recompiled_status` |

Additional diagnostics used by the app's HUD/logs include
`zk_last_frame_micros`, `zk_last_frame_gpu_busy_micros`,
`zk_last_screen_read_micros`, `zk_last_audio_take_micros`,
`zk_recompiled_status`, `zk_dlc_status`, `zk_profiler_start` and
`zk_profiler_hot_spots` (see `src/lib.rs`).

`zk_last_frame_gpu_busy_micros()` is the software GPU's command-list walk inside
the last `zk_run_frame()` (the `gpu` half of the `zk_perf` split); the rest of
`zk_last_frame_micros()` is emulated CPU/HLE work. The shell reads it after
every frame to split `run` in its diagnostics report, so a CPU-bound scene and a
first-use pipeline compile are told apart on a device. It is declared in
`ios/ZakuroBridge.h` because the app calls it.

The hardware functions keep the same error contract as `zk_create`:
`zk_hardware_probe` (no Vulkan device), `zk_set_vulkan_library` and
`zk_set_hardware_option` (invalid arguments), `zk_set_dlc_paths` (invalid path
array/entry), and the presenter calls
(`zk_presenter_create` on a bad view/size, `zk_create_presented` on a load or
device failure, `zk_present` on a presentation failure) write `zk_last_error` on
the calling thread; `zk_set_hardware_renderer` and `zk_set_texture_packs` cannot fail.
`zk_hardware_status`, `zk_set_render_scale` and the presentation functions
are declared in `ios/ZakuroBridge.h` (the Swift bridging header); the probe,
renderer-option and texture-pack switches are declared in `src/lib.rs` only
and are documented here, so the app does not call them today. The build-time `ZAKURO_IOS_HARDWARE` switch needs no
header change.

## Software keyboard (3DS text input)

A 3DS title that needs text (a player name, a message, a password) starts the
console's software-keyboard library applet and waits on it. Zakuro already carries
the applet (`zakuro-core/src/services/keyboard.rs`: `System::keyboard_request()`
and `System::answer_keyboard()`); this crate exposes it to the app, so a title no
longer waits forever:

1. Poll `zk_keyboard_pending(system)` after every `zk_run_frame`. It is a flag
   check, cheap enough per frame.
2. When it reports 1, copy `zk_keyboard_request_json(system)` (NULL when no
   request is open). The document is schema 1 and always within
   `ZK_KEYBOARD_JSON_MAX_BYTES` (16 KiB):

   ```json
   {"schema":1,"hint":"Your name","text":"Link","maxLength":8,
    "buttons":["Cancel","OK"],"valid":"notEmptyNotBlank"}
   ```

   `hint` and `text` are the applet's prompt and initial text,
   `maxLength` is the title's limit in UTF-16 units, `buttons` are the labels
   left to right (the last one confirms) and `valid` is the confirming button's
   rule: `anything`, `notEmpty`, `notEmptyNotBlank`, `notBlank` or
   `fixedLength` (exactly `maxLength` units). The app mirrors those checks for
   the overlay; the non-confirming buttons never apply the rule. A very long
   initial text is cut (never mid-character) to keep the document bounded; the
   answer path truncates what goes back to `maxLength` and to the shared block
   regardless.
3. Stop the frame loop while the request is open: the title is waiting on the
   applet, so further frames would only burn CPU (the desktop frontend stops
   emulating while it types for the same reason). The app clears input and stops
   its audio engine for the same duration.
4. Call `zk_answer_keyboard(system, text, button)` on the runtime serial queue:
   0 answered, -1 bad/null handle, -2 NULL or non-UTF-8 text, -3 no request open.
   Button 0 is the leftmost and the last one confirms; a larger index counts as
   the last button. The title wakes on its next frame, which the app resumes.

The pointer `zk_keyboard_request_json()` returns is library-owned and valid until
the next keyboard call on the same thread (like `zk_recompiled_status`), so copy
it. Polling, reading and answering all belong on the runtime's serial queue. The
three functions are additive: an app that never calls them keeps the old
behaviour (the title simply keeps waiting), and no existing signature changed.

## Guest linear memory (0.4.0)

The 3DS kernel splits FCRAM into `APPLICATION`, `SYSTEM` and `BASE` regions and
a title's ExHeader picks the region its code is mapped from. Linear memory is the
DMA-visible FCRAM whose guest virtual address is the console's linear base
(`0x14000000` for older kernels, `0x30000000` for kernel 2.44 and newer) plus its
physical offset from FCRAM.

Before patch 0027, Zakuro allocated linear memory from the same region as the
title's code. Some retail titles mark their code as system memory but still ask
for a linear block larger than the system region (an observed request is
`0x3063000`, about 50.7 MiB); the guest then failed with
`out of linear memory` and branched to `0x0` on boot. Patch 0027 allocates
linear memory from the APPLICATION region, where the console's linear heap
lives, while code, stack and BSS still honor the ExHeader's memory type. The
boot log now prints the chosen memory region and linear heap base next to the
app-memory line, so a failure is visible without guessing.

## Saved states

The library can write the whole console — CPU, kernel objects, services, GPU
state and the four memories — to one compressed blob between frames and put it
back later, which is what instant save slots need. A blob is tens of MiB: the
raw memories are 128 MiB of FCRAM plus 6 MiB of VRAM and 1 MiB of DSP RAM/AXI
WRAM on an Old3DS build (256 MiB FCRAM on a New3DS build), LZ4-compressed into
one file. The exact size is what `zk_save_state_size` returns; the hard limit in
either direction is `ZK_SAVE_STATE_MAX_BYTES` (512 MiB).

The C ABI is a size → copy protocol, because the compressed size is only known
after the state has been written:

1. `zk_save_state_size(system)` serializes the console once and returns the
   byte count, keeping the blob inside the library.
2. The app allocates that many bytes and calls
   `zk_save_state_copy(system, out, capacity)`, which copies the kept snapshot
   and returns its length. A short buffer copies what fits, logs it, and
   returns the full length so the app can retry with a bigger buffer; the kept
   blob makes the retry cheap. A complete copy releases it.
3. `zk_load_state(system, data, length)` restores a blob: `0` on success, `-1`
   for a NULL handle, `-2` for NULL data or a length past the limit, `-3` when
   refused. Before Zakuro reads the state its container is checked (the magic,
   truncation, the section lengths and that the four memories unpack to the
   sizes this console has), so a truncated or damaged file is refused without a
   many-gigabyte allocation and without touching the running console. Zakuro
   then checks the state's format version and title ID and applies nothing
   unless the whole state was read and accepted. The reason for a failure is in
   `zk_last_error` on the calling thread; a success clears it.

A measured state is a snapshot of the console at the `zk_save_state_size` call:
running frames afterwards does not change the bytes the copy gets. It is
released by a complete copy, `zk_save_state_discard`, a load, `zk_destroy`, and
the next measurement of any handle. An app that measures a state and then
abandons it must call `zk_save_state_discard`, because the kept blob is the
size of the state (tens of MiB).

Saves are not files at this level: the app decides where the bytes go (writing
a temporary file and renaming it into place is the safe order) and reads them
back before `zk_load_state`. Save and load are not thread-safe either: pause
the frame loop and call them on the runtime's serial queue like every other
handle call. After a successful load, drop the audio buffered before it (the
DSP state went back too) and refresh the HUD; the state also carries the GPU's
guest-side state, and the hardware paths rebuild the host GPU state from the
restored memory on the next frame.

## Cheat codes

A title's Action Replay / Gateway codes run through Zakuro's own cheat engine:
`System::run_frame` calls `cheats::run` at the start of every emulated frame,
before the CPU steps, so the ABI in [`src/cheats.rs`](src/cheats.rs) only loads,
writes, lists and switches the player's file — there is no tick call to make and
no frame loop to pause for a load or a toggle; a switch applies from the next
frame.

- **The file belongs to the app.** The path is an argument, never
  `Config::data_dir`: the shell keeps `Documents/Cheats/<TITLEID>.txt`, outside
  the per-game data directory (the Save Manager archives that directory
  wholesale) and under the app's Files sharing, and decides when a title's file
  is imported, edited and saved.
- **Format.** The text Citra and Azahar write: `[name]` sections, `*` notes, a
  `*citra_enabled` marker and `XXXXXXXX YYYYYYYY` lines. `zk_cheats_load` uses
  the runtime's own parser; a malformed line is kept and written back but not
  run (`invalidLines` in the JSON), like Citra.
- **Limits.** 256 KiB per file, 128 cheats and 1024 lines per cheat at this
  level; the runtime additionally caps one cheat at 100000 executed steps per
  frame, so a looping code cannot freeze the frame loop.
- **What it does not do.** Turning an entry off does not undo the bytes it
  already wrote (Citra behaves the same). A code that patches the game's code
  has to run the affected functions in the interpreter on an AOT build, so data
  patches are the supported case.
- **No bundled database.** Upstream Zakuro also carries a community
  "enhancements" table keyed by title; `patches/0011-remove-enhancements-data.patch`
  removes it from this build (the loader still calls `enhancements::build` and
  gets nothing), so no code line or title name is compiled into
  `libzakuro_ios.a`. `scripts/build-zakuro-ios.sh` fails the build if the table
  is in the library.

## Threading

- `zk_system_t` is not thread-safe.
- Every call that takes a handle must run on one serial queue.
- `zk_last_error` returns a thread-local pointer valid only until the next call
  that records or clears an error on the same thread; copy the text before
  hopping queues.
- The software-keyboard calls take the handle too: poll
  `zk_keyboard_pending`/`zk_keyboard_request_json` after a frame and answer with
  `zk_answer_keyboard` on the same serial queue. The JSON pointer is thread-local
  and valid only until the next keyboard call on that thread.
- `zk_destroy` must not run concurrently with any other call on the handle.
- Save and load follow the same rule and run between frames: a save or load
  copies the whole console (tens of MiB) and can take from tens of milliseconds
  to about a second, so the frame loop should be paused for it.
- The hardware switches (`zk_set_hardware_renderer`, `zk_set_vulkan_library`,
  `zk_set_hardware_option`) are process-wide and are read by the next
  `zk_create`; call them on the runtime's serial queue before loading a ROM.
- A presenter (`zk_presenter_t`) is not thread-safe either. Create, resize and
  destroy it on the main queue (it wraps a `UIView`); call `zk_present` on the
  same serial queue as `zk_run_frame`, after the frame completed, and change its
  layout/orientation on that serial queue too while a system is presenting (or
  on the main queue before a load starts). Destroy the systems loaded with
  `zk_create_presented` before the presenter.

## Linked AOT code

3dsrecomp writes generated C plus the `recomp_abi`, `recomp_entries` and
`recomp_modules` tables. Compile that C for `arm64-apple-ios` into `libgame.a`
and link it into the app. `zk_create` builds Zakuro's `Linked` value from those
tables; the loader checks the title ID and interface version and falls back to
the interpreter when they do not match. The accepted interface range is
`recomp-abi`'s `OLDEST_ABI..=ABI` (currently 4..=8): code generated for an
older interface still runs, and the pinned 3dsrecomp generates interface 8.

A port can have a **single code unit**: 3dsrecomp writes the module count as
`units.len() - 1`, so a program with no CRO modules has
`recomp_module_count == 0` and an empty `recomp_modules` table. That is a
complete program - all of its code is in `recomp_entries` - and the loader,
`recomp-abi`'s `Library::linked` and the run path all accept it; nothing reads
the empty module table. A GamePack may therefore pass `modules == NULL` when
`module_count == 0` (registration replaces it with a non-NULL placeholder so
the empty slice is well-formed); the entries and origins tables and a non-zero
entry count are still required. `src/gamepack.rs` has regression tests for this
shape.

## Hardware rendering (Metal via MoltenVK)

There are two levels, and the app picks the better one it can run:

- **A1, presented** — the app owns a `UIView` whose backing layer is a
  `CAMetalLayer`, creates a presenter for it (`zk_presenter_create`) and loads the
  ROM with `zk_create_presented`. The renderer draws on the presenter's Vulkan
  device (`direct` presentation), and `zk_present` shows the frames straight from
  the GPU: no `zk_read_screen`, no `CGImage`. If the GPU renderer cannot start,
  the loader falls back to software and the presenter uploads the pixels through
  the same layer (`zk_present_mode` = 2), so the app still has no readback code
  and a real Metal layer. The system Metal Performance HUD can attach to that
  layer.
- **A0 / readback** — plain `zk_create` (+ `ZAKURO_IOS_HARDWARE=1` for the GPU
  renderer): screens are read back with `zk_read_screen` and shown as `CGImage`.
  This is the fallback when no presenter can be made (for example no MoltenVK in
  the app) and the path used by non-presented builds.

The loader always falls back to software with a `zk[WARN]` log line when a
device cannot start, and `zk_hardware_status` reports what a loaded system ended
up drawing on (including whether the screens go straight to the layer or are
read back).

The `zk_perf` line's `gpu` field means CPU-side command-list/submit time when
the hardware renderer is on, not software rasterisation time; compare software
and hardware builds on the same scene. The system Metal Performance HUD
(`MetalHudEnabled` in the test IPA's Info.plist) shows FPS/GPU/memory alongside
the in-app HUD.

## Texture packs

Zakuro swaps a title's own textures for the PNGs of a texture pack made for
Citra or Azahar. The iOS FFI leaves this on by default (upstream's
`Config.texture_packs` default); `zk_set_texture_packs(0)` turns it off
for the next load, and like the renderer switches it is process-wide and does
not touch a system that is already running. A pack needs the host-GPU renderer
(`zk_set_hardware_renderer` / `zk_create_presented`): with the software
renderer the loader warns and leaves a pack out.

The pack goes in the title's mods folder under the data directory the app passes
to `zk_create`. That directory is the app's runtime data directory for the
title (`Documents/data/<TID>`; the game data itself stays in
`Documents/Games/<TID>`), so the pack path is:

```text
Documents/data/<TID>/mods/<TID>/textures/
    pack.json                              optional, Citra/Azahar's
    <any folders>/tex1_<W>x<H>_<hash>_<fmt>.png
```

The title id in both folders is the 16-digit hexadecimal title id, upper or
lower case. The layout is exactly what a Citra/Azahar pack puts in its
`load/textures/<TID>/`: PNGs in any folders under the top folder, plus an
optional `pack.json`. Its contents are read with Citra/Azahar's rules:
`options.use_new_hash` (hash the texture's bytes as memory holds them, or
the rows as Citra uploaded them), `options.flip_png_files` (true asks for a
vertical flip of the PNG; false means the file already has its top row first),
and the `textures` map that gives file names hashes. A pack without the
option keeps the top-first/no-flip default. Patch 0026 fixed explicit
`flip_png_files` values being applied backwards: a false pack used to be
flipped, which turned HD UI and glyph atlases upside down and showed repeated
lower-screen tiles. Without a `pack.json` the pack is taken as Citra's older
row-hashed one. A nested
`pack.json` is used when the top folder has none, so a pack copied with the
`load/textures/<TID>` folders around it still works.

Each PNG is named `tex1_<width>x<height>_<hash>_<format>` (with `.png`
and anything after it, like Azahar's optional `_mip0`): the hash is
CityHash64 of the texture, hexadecimal, and the format is the decimal texture
format number the dump used, for example `13` or `0`. A file whose name
has no usable hash can still be mapped through `pack.json`'s `textures`
map. Only colour PNGs are read: DDS and KTX files are skipped with one warning,
and Citra normal maps (a `.norm.` part before `.png`) are left alone
because its OpenGL renderer is the only one that draws with them. Only textures
the game reads from memory are replaced, never ones the GPU drew. Pictures load
lazily: only pictures for textures the game actually draws are decoded, and a
32 MiB decoded-picture budget (with a 16 MiB cap for one
picture) stops a large pack from decoding all of itself at once — a 430-picture,
325 MiB UI pack is what made a 2+ GiB ROM + AOT pack process abort in the Rust
allocator on iOS. A decoded picture is given back as soon as the GPU has it;
a picture that cannot be read, decodes past its budget, or does not fit the GPU
is logged and the game's own texture stays. PNG decoding uses bounded
allocations and the remaining failures fall back the same way instead of
aborting the app.

An HD pack can upscale a texture 2x, 4x or 8x, so its PNG is much bigger than the
texture's own size (a 1024x1024 texture can arrive as a 4096x4096 PNG). Such a
picture is decoded a row at a time and reduced, nearest row/column, to the size
in its name as it streams, instead of allocating the whole HD PNG and then the
whole picture. The base picture still has to fit `MAX_PICTURE_BYTES` and the
global budget; the HD detail above the texture's own size is not kept (that is
the price of bounded memory; 0.4.0 targets the original resolution). Interlaced
PNGs are rejected with a warning, as before for other unreadable pictures.

HD alpha-only A4 pictures are the exception: A4 (format 11) is used for font and
UI atlases, and an HD upscale of one makes the lower screen show repeated glyph
tiles. A picture whose name says format 11 and whose PNG is larger than the
texture's named size is therefore left as the game's own texture (a native-size
A4 picture is still replaced). The upper screen keeps the other formats' HD
pictures. The decision is logged once per requested picture.

The picture's place in the pack is checked too: its name says the width, height
and format of the texture it replaces, and a hash match whose name disagrees is
ignored, so a wrong hash cannot put, for example, a font sheet over an unrelated
UI texture. Hash matching tries the `use_new_hash` mode pack.json asks for, the
other Citra mode, and, for packs whose new hash covers the mip levels, a hash of
all the texture bytes.

Diagnostics (all on stderr, so `idevicesyslog` shows them):

- `zk_create` logs whether the pack folder exists and its path, or that no
  pack folder is there. `zk_set_texture_packs` logs which state the next
  load uses.
- The loader logs `texture pack in <dir>, N pictures, textures hashed by their
  bytes` / `as Citra uploaded them` once a pack opens; a pack with no
  readable PNG is treated as absent.
- Warnings name files/packs it could not read, DDS/KTX pictures it skips, or a
  pack it left out because the renderer stayed in software. Per-picture failures
  (decode, budget or GPU limits) are warnings too; the original texture stays.
- During play the loader logs, every 256 lookups:
  `texture pack: matched H of M lookups so far, U of R requested pictures used,
  S skipped HD A4/font atlases, P pictures in the pack`. H/M is the lookup hit
  rate; U/R is the pack's own coverage (R is how many distinct pack pictures the
  runtime has actually asked for), which is what a texture pack's replacement
  coverage means; S are the HD A4/font atlases deliberately left original. A
  430-picture UI pack only covers UI textures: on a title whose session requests
  thousands of textures, M can be much larger than R and the H/M percentage says
  nothing about the pack's mapping.
- Each requested picture's decision is logged once:
  `texture pack: replacing a WxH Format texture with <file>` or
  `texture pack: keeping the game's WxH Format texture, <file> is an HD
  A4/font atlas`, plus a debug line when the name size/format disagrees.
- The upstream dump switches need no FFI and are read once, when the first
  texture is recorded: `ZAKURO_DUMP_TEXTURES=<folder>` saves each requested
  texture as a Citra-named PNG, scaled by `ZAKURO_DUMP_SCALE` (`1`–`8`,
  default `1`), and `ZAKURO_TEXTURE_HASHES=<file>` appends its hashes. Set them
  in the app's environment before the app process starts (a shell diagnostic
  profile can do that, the same way it sets `ZAKURO_GPU_TIMES`); changing them
  later needs an app restart, and an app-sandbox path (Documents, Caches) is
  fine as long as the app can write it. See `docs/system-settings.md`.
- A host coverage check reads a `ZAKURO_TEXTURE_HASHES` dump and the original
  pack (no renaming needed) and prints both fractions, plus an optional
  `pack.json` `textures` mapping for the pictures that were requested:

      python3 launcher/windows/tools/texture_pack_coverage.py <pack dir> <hashes.txt> [--write-pack-json out.json]

  It reports 100% mapping coverage when every pack picture the runtime asked
  for matched; pictures it did not ask for are listed as absent, not mismatched.
- The runtime can classify its own misses for that tool and for device
  diagnostics (patch 0029): with `ZAKURO_TEXTURE_COVERAGE=<file>` set before
  the load it writes a schema-1 coverage report there every 256 lookups and
  once when the pack goes, and logs a one-line summary. Each miss is classified:
  `shape` (the hash matched, the name size did not), `format` (name format
  did not), `hd-a4-font-atlas` (the 0025 policy kept the game's texture),
  `too-big` (the texture is past what a pack picture may replace) or
  `no-picture` (no picture's hash is the texture's in either hashing mode).
  Optional `ZAKURO_TEXTURE_COVERAGE_SAMPLES=<n>` (default 4, `0` = none)
  adds sample lines with the texture and the candidate hashes.
  `docs/texture-coverage.md` has the field contract and how the fields line up
  with the tool's output above; without the switch nothing extra is logged or
  written, and which pictures replace which textures is unchanged.
- To find the hash of a texture to replace: Citra/Azahar texture dumps are named
  with the same `tex1_...` hash, and a pack's `pack.json` maps known
  file names to hashes. If a picture does not appear, check the title id folder
  (upper/lower case), the `use_new_hash` mode the pack was made with, the
  hash and format in the name, that the file is a PNG (not DDS/KTX or a normal
  map), and that the host-GPU renderer is on; the log lines above say which pack
  was loaded and which files were skipped. A picture whose name does not
  agree with the texture's size/format also stays original.
- Decoded pictures are bounded by `DECODED_BUDGET` (32 MiB) and
  `MAX_PICTURE_BYTES` (16 MiB) in `crates/zakuro-gpu/src/pack.rs`; there
  is no larger decoded LRU cache, and a picture that is not yet uploaded keeps
  the game's texture meanwhile. HD source detail above the texture's named size
  is dropped while streaming, and an interlaced pack PNG stays original.
- HD A4/font atlases (format 11 upscaled in a pack) are deliberately not
  replaced: the lower screen stays the game's own glyph atlas and therefore
  clean, at the cost of not getting the pack's HD font. The upper screen and
  non-A4 UI textures keep their HD replacements.
- Pack hashes belong to the version the pack was dumped from. Some packs are
  made for a title's update (the tested UI pack's hashes match the MHXX update
  v4.8.0 content, not the base cartridge); load the title's update and the pack
  matches the textures the runtime asks for. A pack picture whose hash is never
  requested is not a mapping failure, it belongs to a screen this session did
  not reach.

## Downloadable content (DLC) (0.4.1)

A title's DLC are data packs it opens by content index, shipped as decrypted
CIAs. The launcher pushes them to `Documents/Games/<BASE_TITLE_ID>/dlc/*.cia`,
the app discovers the files itself and hands their paths to
`zk_set_dlc_paths` before `zk_create`/`zk_create_presented`; the runtime keeps no
folder contract of its own. `docs/dlc.md` is the full contract (paths, C ABI,
Swift example, log/status lines, title id rules and limits); the short version:

- The next load checks every file before the loader reads it: a decrypted DLC
  CIA whose title id **low 32 bits** equal the base game's (a game, its update
  and its DLC differ only in the title id's high half: `00040000`, `0004000E`,
  `0004008C`; the loader's own `same_game` rule), holding readable RomFS
  contents. The base ROM's title id comes from
  `zakuro_fs::rom_program_id` (patch 0028), which reads only the executable NCCH
  header.
- Encrypted files, a base game or update CIA (those carry executable code),
  another game's DLC, a file holding none of its contents, an encrypted or
  executable content, and duplicate paths' extra copies are refused or noted;
  two files carrying the same DLC title attach the first and refuse the second.
  Only accepted paths reach `Config.dlc`.
- A refusal **never fails the load**: the base game runs, the log line
  `zk_create: DLC left out: <path>: <reason>` says why, and `zk_dlc_status`
  reports what attached and what did not, so the app can show it.
- DLC is data-only: its bytes are read through the RomFS by the FS service and
  never executed, and the preflight runs no guest code. The AOT-only path is
  unchanged.
- The loader logs each attached DLC with its title id, version, path, held
  content indexes and missing indexes (patch 0028), so `idevicesyslog` alone
  shows what was matched.

Tests build synthetic decrypted CXI/CIA fixtures in memory
(`zakuro_fs::testing`; no game data is committed): valid, encrypted, low-half
mismatch, base/update CIA offered as DLC, missing contents, duplicate paths, two
files of one DLC title, encrypted content and executable content, plus two
`zk_create` integration tests through the FFI.

## GPU execution timing and renderer A/B switches (0.1.3)

`zk_perf`'s `gpu` column times the host's command-list walk, which is what the
CPU records; it is not how long the GPU executes the frame. The renderer can
measure that itself with Vulkan timestamp queries: with `ZAKURO_GPU_TIMES=1`
set before a load (the app's diagnostic GPU profiles do) every change of work
kind stamps the GPU's clock, and the per-kind totals, pipeline statistics and
the host's waits for the GPU are kept. It costs timestamp writes and fence
reads, so a normal build leaves it off.

The app reads it through:

| C ABI | What it reports |
|---|---|
| `zk_gpu_timing_status()` | 1 when the times are being measured |
| `zk_gpu_exec_micros_per_frame()` | real GPU execution time per frame, the average of the last 60-frame window (the same number the system Metal HUD shows) |
| `zk_gpu_times_line(out, capacity)` | the window's breakdown: time per kind (`draw`, `upload`, `clear`, `transfer`, `capture`, `copy`, `download`, `barrier`, `upright`, `readback`, `other`), render passes, barriers, draws, the host's waits, the shaded vertices/primitives/fragments per frame, the render targets by GPU time (`target 0xADDR WxH[+d] X.XXms/f (N passes, M draws)`, the one that cost most first), the per-pass report (`zk_passes:`: the dominant target's passes in recording order, each one's GPU milliseconds, draws, depth and twin, and what ended the pass before it, with the window's pass breaks), the kinds of work the batches started (`ops ...`), the draw-state classes by GPU time (`draw_classes`: `blend/alpha/tex/write/coverage X.XXms/f N/f Y.YYMpx/f`, the class that cost most first, see below), the `safe_skips N/f D.DDMpx/f` counter, and, when the opaque sort is on, `sorted N/f of M/f draws in R/f runs` with the reason each draw was held or not |

The periodic log line gains `gpu_exec X.XXms/f passes N/f barriers M/f` (plus
`shaded V/P/F` when the device keeps pipeline statistics), and a second
`zk_gpu:` line has the full breakdown. Every render target a timestamped batch
draws into is timed as well, and a `GPU render targets over N batches: ...`
line (log target `zakuro_gpu::passes`) names the targets that cost most, so the
largest render pass of a title can be identified without guessing. Each
timestamped pass is also kept as an instance with its own milliseconds, draws,
depth, twin and the reason the pass before it ended, and a `zk_passes:` line
(log target `zakuro_gpu::passes`, carried in `gpu_times_line`) reports the
dominant target's passes in recording order: that is what says whether a title's
run of passes into one buffer is a depth switch, a texture upload, a transfer or
a capture, and what a pass merge would join. The numbers
come from
`zakuro_gpu::GpuTimes`, the same type the desktop renderer can log with
`ZAKURO_GPU_TIMES=1` (`GPU over N batches: ...` lines).

A frame that is fill bound needs its draw time split by draw state, not only by
render target. `ZAKURO_GPU_TIMES=1` also buckets the draw time five ways: the
blend kind (off, the usual source-alpha over, anything else), whether the alpha
test is on, how many texture units are enabled, what the draw may write (color
and depth, color only, a partial color mask, nothing) and how much of the target
its triangles estimate to cover (under a sixteenth, under a quarter, more; a
draw the GPU shades has no placed vertices so its coverage is unknown). That is
`3 x 2 x 4 x 4 x 4` classes. The timestamp is written when the class changes,
not on every draw, so the buckets cost a handful of extra query writes per
batch instead of one per draw; the time between two stamps goes to the class of
the draw before it, and the draws and the pixels their triangle areas add up to
are counted per class the same way. A `GPU draw classes over N batches: ...`
line (log target `zakuro_gpu::draws`) lists the ten most expensive classes with
their milliseconds, draws and estimated megapixels, and `gpu_times_line` carries
the same as `draw_classes ...` plus `safe_skips ...`. Time and pixels per class
together say what a class's milliseconds buy: a class whose ms/f is high and
whose Mpx/f is higher than the frame's pixels is overdraw, and the fragment
cost per megapixel is what a texture/ALU change would have to lower.

Renderer switches the diagnostic profiles use (all default off, read once when
the renderer is built, so set them before a load):

| Variable | Effect |
|---|---|
| `ZAKURO_FAST_CLEARS=1` | a clear of every row goes through `vkCmdClear*Image` instead of a render pass with LOAD+STORE: it writes the rows and nothing else |
| `ZAKURO_FAST_BARRIERS=1` | the barrier a render pass waits for after a target switch is scoped to the attachment and transfer stages instead of `ALL_COMMANDS` |
| `ZAKURO_SORT_OPAQUE=1` | opaque draws of a render pass whose state may be reordered (depth test and write on, no blending or logic op, no stencil writes, vertices placed on the CPU so their depth is known) are held back and recorded front to back, the nearest first, so the early depth test drops the fragments hidden behind them. Alpha test and partial colour masks no longer keep a draw out: they cannot change what any order draws. Draws at the same depth keep their order (stable sort), everything else keeps the title's order, and the picture must not change. Every draw's reason is counted (`off`, `twins`, `no-pass`, `no-depth`, `compare`, `write-off`, `blend`, `logic`, `stencil`, `gpu-vertices`, `no-vertices`, `sorted`) and a `zk_sort:` line says whether it engaged at all |
| `ZAKURO_MERGE_PASSES=1` | a draw the guest gives no depth buffer, into the color buffer a pass with depth is already drawing into, keeps that pass and draws with the depth attachment it has and no depth test or write: the picture is the same and the pass does not end and begin again. The line gains `merged N draws/f` |
| `ZAKURO_DEDUPE_CAPTURE=1` | a capture of a surface asked for again in the same batch, with nothing drawn since the last capture, is skipped; the line gains `captures_skipped N/f` when it happens |
| `ZAKURO_GPU_TIMES=1` | the GPU's own timestamped execution times above (diagnostic only) |
| `ZAKURO_MEASURE_NOBLEND=1` | measurement only, the picture is wrong: every blending draw is written as if the blend were off, so the time blending and its read of the destination cost can be measured apart from the rest of the draw |
| `ZAKURO_MEASURE_FLAT=1` | measurement only, the picture is wrong: every fragment is drawn as one color, with the combiners, the texture fetches, lighting, the procedural texture and the fog neutralized in a copy of the draw's registers. What the draw time loses against the normal build is what the fragment work adds beyond fill and blending |
| `ZAKURO_SAFE_SKIPS=1` | math-equivalent: a draw that can change neither buffer is left out as a whole (no color writes, no depth write and no stencil write, or a blend that leaves the destination as it is), and the time and pixels it would have cost are counted in `safe_skips N/f` instead. The picture must not change |
| `ZAKURO_MEASURE_TEXONLY=1` | measurement only, the picture is wrong: the fragment shader samples the texture units the draw has and outputs their sum and the vertex color, with the combiners, fragment lighting, procedural texture, fog and alpha test left out. `baseline5 - texonly` is what that fragment ALU costs and `texonly - flat` what the texture fetches cost |
| `ZAKURO_FRAG_SPECIALIZE=1` | math-equivalent: a second build of `raster.frag` takes the draw's fragment lighting (the lights on, its switches, the bump and shadow words), the fog's switch and each unit's wrapping as specialization constants, so the driver compiles away the light loop's shape, the fog's test and the border comparisons of units that do not border. The picture must not change; the GPU line counts the draws in `frag_build specialized N/f` |
| `ZAKURO_FRAG_FAST_MATH=1` | math-equivalent apart from rounding: a second build of `raster.frag` without `precise`, so the driver may contract multiply and add into fused operations and approximate. The picture must stay visually the same; the GPU line counts the draws in `frag_build fastmath N/f` |
| `ZAKURO_FRAG_FAST_MATH=1` + `ZAKURO_FRAG_SPECIALIZE=1` | both fragment switches at once: a third build of `raster.frag` with the specialization constants *and* without `precise` runs, so the two savings apply to the same draw. Math-equivalent apart from rounding; the GPU line counts the draws in `frag_build specfast N/f`. Setting only one switch keeps that switch's own build |

**Release default from 0.1.3:** a normal build enables only
`ZAKURO_FRAG_FAST_MATH=1` (`MoltenVKTuning.releaseRendererDefaults`, applied
when no diagnostic GPU profile is selected; an explicit
`THREEDS2APPLE_RENDERER_OPTIONS=ZAKURO_FRAG_FAST_MATH=0` disables it). The
combined build stays diagnostic: it measured within noise of fast-math alone
and the specialized build costs one more pipeline shape per state.

The other hidden renderer switches (`ZAKURO_GPU_SHADERS` / `ZAKURO_CPU_SHADERS`,
`ZAKURO_FLOAT_DEPTH`, `ZAKURO_DEPTH_BLITS`, `ZAKURO_STATIC_BLEND`,
`ZAKURO_GENERIC_SHADERS`, `ZAKURO_INTERPRET_SHADERS`, `ZAKURO_WAIT_FOR_SHADERS`)
predate 0.1.3 and keep their defaults. The 0.1.3 switches change GPU state and
scheduling, never the rendered picture; `ZAKURO_GPU_SHADERS` is the one that
moves vertex shading between CPU and GPU and is a measurement switch of its own.

The GPU timing and the switches are in
`ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch`,
`0004-gpu-pass-times-and-opaque-sort.patch`,
`0005-gpu-sort-reasons-and-pass-merge.patch`,
`0006-gpu-draw-classes-and-safe-skips.patch` and
`0007-gpu-fragment-builds.patch` (the fifth round's fast-math, texonly and
specialized builds of the fragment shader, and the sixth round's combined
fast-math + specialized build), applied to
the gitignored Zakuro checkout by `scripts/build-zakuro-ios.sh`, so a static
library built from this repository carries all of them. `scripts/README.md` has
the A/B build and measurement procedure.

## Tests

The unit tests run inside the Zakuro checkout (the build script creates it and
copies this crate in):

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib
ZAKURO_LINKED_PROGRAM_ID=<16-hex-title-id> cargo test -p zakuro-ios --lib --features linked

# Host Vulkan/MoltenVK probe: builds and drops a device. Ignored by default;
# a machine without Vulkan (or MoltenVK) fails it by design.
cargo test -p zakuro-ios --lib -- --ignored hardware_probe_makes_a_device
```

The GamePack registration rules have host tests in `src/gamepack.rs`
(`register_accepts_a_single_code_unit`, `register_rejects_invalid_tables`,
`register_refuses_an_unaccepted_interface_version`). They use synthetic tables,
so they need no ROM and no generated archive:

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib gamepack
```

The presenter FFI has its own host tests (argument validation and the
normalised-touch → lower-screen mapping) in `src/presenter.rs`; unlike
`hardware_probe_makes_a_device` they need no Vulkan. The device verification
steps for hardware rendering and presentation are in [METAL.md](METAL.md) §8.

The saved-state ABI has host tests in `src/savestate.rs`: NULL and argument
validation, the kept-state life cycle, the container preflight against
truncated, damaged and foreign states, and a real save → load round trip on a
console with no ROM loaded. They need no game either, only a few hundred MiB of
host RAM.

The cheat ABI has host tests in `src/cheats.rs`: parsing CRLF files and
enabled markers, the file/count/line limits, the JSON escaping and its bound,
the atomic save (no `.tmp` left behind), and a `System` with no ROM loading,
toggling, writing and reloading a file through the C functions:

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib cheats
```

The software-keyboard JSON and ABI have host tests in `src/lib.rs`
(`keyboard_json_carries_every_field`,
`keyboard_json_escapes_quotes_and_control_characters`,
`keyboard_json_caps_a_huge_initial_text`, `keyboard_ffi_round_trips_a_request`, ...).
They build a `System` with no ROM, open the applet with a synthetic configuration
and answer it through the C functions:

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib keyboard
```

The DLC preflight and the two DLC ABI functions have host tests in `src/dlc.rs`
and `src/lib.rs`: synthetic decrypted CXI/CIA fixtures (built by
`zakuro_fs::testing`, no game data) for a valid DLC, an encrypted CIA, another
game's DLC (low-half mismatch), a base/update CIA offered as DLC, missing
contents, duplicate paths, two files of one DLC title, an encrypted content and
an executable content; the setter's argument errors and clearing; and two
`zk_create` integration tests (one valid DLC attached, one refused DLC that does
not fail the load). They need no ROM and no keys:

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib dlc
```

The 0.5.0 console settings have host tests in `src/settings.rs` (the region
table and invalid values, country/language/clock/birthday reaching `Config`,
texture sampling and the right eye reaching `Config`, the New 3DS switch,
username/MAC/device id and play coins/steps reaching `Config` (and their
invalid-value errors), the camera frame mapping/copy/replace/clear/limits life cycle plus the live-frame
test (frames sent after a load reach the running camera source), the amiibo
decrypted-dump and wumiibo-identity-only load and live clear with synthetic
dumps only, and the decrypted-bin error reporting; keys.bin is never read), plus the patched core/GPU's tests for the
region override order (`loader::tests::app_settings_beat_the_title_and_force_3d_off`),
the cfg country/birthday (`services::cfg::tests::the_birthday_and_country_follow_the_config`),
the right-eye framebuffer drop (`tests::keeping_the_right_eye_out_drops_its_framebuffer`)
and the GPU filter override
(`raster::hardware::tests::the_apps_sampling_mode_overrides_the_games_filter`).
The integration tests build a synthetic game, so they need no ROM:

```bash
cd third_party/zakuro
cargo test -p zakuro-ios --lib settings
```

The patched core's decrypted-only amiibo module and nfc:u service have their own
tests (synthetic decrypted dumps only; there is no crypto/keys code left):

```bash
cd third_party/zakuro
cargo test -p zakuro-core --lib services::nfc
```

## Layout

```text
src/lib.rs       C ABI, handle/error handling, linked table wiring, hardware FFI,
                 software-keyboard JSON/FFI
src/presenter.rs A1 CAMetalLayer presentation: presenter/swapchain FFI, touch mapping
src/savestate.rs  saved states: size/copy/discard/load FFI, container preflight
src/cheats.rs    cheat file FFI: load/save/count/json/set_enabled, atomic write
src/dlc.rs       DLC: pending paths, per-load preflight (title low half, decryption,
                 content RomFS, executable-code refusal), per-handle status reports
src/settings.rs  console settings (region/country/language/clock/birthday), texture
                 sampling, right-eye off, camera picture: pending store + FFI
docs/dlc.md      DLC data contract and C ABI for the app (ios-ui, T-DLC3)
docs/texture-coverage.md  texture pack coverage report contract (patch 0029, T-D2)
docs/system-settings.md   console settings / camera C ABI and value tables (0.5.0)
src/perf.rs      frame-time logging and profiler helpers
build.rs         linked-build title ID validation
Cargo.toml       staticlib crate; `linked` and `profiling` features
METAL.md         Metal/MoltenVK evaluation, A0/A1 plan, build and device steps
patches/         upstream Zakuro patches: the iOS MoltenVK lookup, the
                 5 s pipeline-cache save interval, the GPU A/B switches and
                 presenter layouts, and the enhancements-data removal
```

## Limitations

- Only the base ROM is passed to the runtime; update and DLC are not exposed
  through the C ABI. Texture packs work from the mods folder described above,
  but the app has no settings UI for them yet; other mods' code/data files are
  not exposed.
- The GPU is software-rendered by default. The MoltenVK hardware path and its
  CAMetalLayer presentation are experimental and still being evaluated on device.
- A presented session reuses one presenter (and one Metal view) for its lifetime;
  the swapchain is rebuilt on rotation/layout changes. 3D stereo and frame
  interpolation are not exposed by the app; texture packs run, but only through
  the C ABI switch above (no settings UI yet).
- Generated game code is game-derived and must never be committed.
- Cheat codes that patch a game's own code are not a supported case on the AOT
  path: the functions they change fall back to the interpreter. Data patches
  (memory writes) are what the shell exposes.
- Japanese (and other CJK) text drawn through the console's shared font needs a
  host font: iOS exposes no readable system font file, so without one the
  runtime falls back to its ASCII bitmap font and CJK glyphs show as "?" (a
  title that never asks for those glyphs is unaffected). `patch 0034` adds
  `ZAKURO_SHARED_FONT=<path>` for the Japanese font the App bundles (e.g. Noto
  Sans JP, OFL); `patch 0035` adds Simplified Chinese for Chinese patched
  titles: set `ZAKURO_SHARED_FONT_LANG=sc` (default `jp`) and point
  `ZAKURO_SHARED_FONT_CJK=<path>` at the App's Simplified Chinese font (e.g.
  Noto Sans SC, OFL). With `sc`, the character table is GB2312 (6,763 hanzi
  plus symbols and full/half width forms) instead of JIS X 0208; a missing or
  unusable Chinese font, or an unrecognised language value, logs a warning and
  falls back to the Japanese font. Both paths are read once, when the shared
  font is first built, so set the variables before `zk_create`. The fonts'
  license texts must ship in THIRD_PARTY like the other third-party inputs.
- `patch 0036` adds `ZAKURO_SHARED_FONT_BLOCK=<path>`: a user's own dumped 3DS
  shared font block (the console's full CFNU/CFNT block, e.g. 3,145,728 B from
  the user's own console) wins over all generated fonts above, so titles can
  draw the console's complete glyph set without a host font on the device. The
  file is validated before use (status 2 at 0x00, format 1 at 0x04, block size
  at 0x08 with 0x80 + size inside the file, size at most the console's
  0x332000, CFNU/CFNT at 0x80) and truncated to its header size; a missing or
  invalid file logs a warning and falls back to the generated font. The user's
  block is never bundled with the App or the shell and never committed: only
  its path is set before the first load.
- Amiibo needs a user-provided, already decrypted 540-byte bin (a full
  amiitool `-d` plaintext or a wumiibo identity-only generic bin). The runtime
  has no Nintendo keys, no keys.bin handling and no decryption path: an encrypted
  retail dump is refused with a "please provide a decrypted amiibo bin" message.
  An identity-only bin gets a random UID and zero appdata/settings, exactly as
  wumiibo presents it.
