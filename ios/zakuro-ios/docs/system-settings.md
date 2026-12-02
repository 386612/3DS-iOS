# Console settings (0.5.0-beta1): the runtime side

> The FFI the app's Settings pages call to set the console values a title reads
> and the graphics options the runtime draws with. Prototypes live in
> ios/ZakuroBridge.h, the implementation in src/settings.rs (plus patch 0030 for
> the core/GPU parts). ios-ui owns the pages; this file is the contract.

All calls are process-wide and **apply to the next zk_create() /
zk_create_presented()**: a system already loaded keeps what it started with
(destroy it and load again to change). None of them changes an existing FFI's
semantics, and none of them touches the AOT path: they only pick values the
guest reads (cfg blocks, the shared page) or the renderer samples with, so
AOT-only is unchanged.

Each call returns 0 on success. A bad argument returns -1, leaves the previous
setting in place and records the reason in zk_last_error() on the calling
thread (copy it there and then, like every zk_last_error() read).

## The calls

| C prototype | Values | Effect on the next load |
|---|---|---|
| int32_t zk_set_region(int32_t region) | 0 automatic, 1 JPN, 2 USA, 3 EUR, 4 AUS, 5 CHN, 6 KOR, 7 TWN | Config.region_override. 0 lets the title's product code pick the region; an explicit value is applied after the loader sets the automatic one, so it beats it. |
| int32_t zk_set_country(int32_t country) | 0 automatic, else the 3DS country code (0..=255; 49 = US, 110 = UK) | Config.country. cfg block 0x000B0000/1 reports it. Automatic keeps the old rule: 49 when the region is America, else 110. |
| int32_t zk_set_language(int32_t language) | 0 JA, 1 EN, 2 FR, 3 DE, 4 IT, 5 ES, 6 ZH-CN, 7 KO, 8 NL, 9 PT, 10 RU, 11 ZH-TW | Config.language (cfg block 0x000A0002 and the shared page). |
| int32_t zk_set_clock(int64_t millis_since_1900) | negative = device clock (default), >= 0 = fixed | Config.clock. A fixed clock makes a run repeat exactly. |
| int32_t zk_set_birthday(int32_t month, int32_t day) | 1..=12, 1..=31 (default 1/1) | Config.birthday. cfg block 0x000A0001 reports it. |
| int32_t zk_set_texture_sampling(int32_t mode) | 0 game (default), 1 nearest, 2 linear | Config.texture_sampling. The host-GPU rasterizer overrides the filter the draw's texture parameters ask for, keeping the game's wrapping and mip levels. Texture-pack pictures (patches 0023-0029) keep their own filtering. |
| int32_t zk_set_disable_right_eye(int32_t enabled) | 0 off (default), 1 on | Config.disable_right_eye. Forced 3D off and only the left eye, see below. |
| int32_t zk_set_camera_frame(int32_t camera, const uint8_t *rgba, uint32_t width, uint32_t height) | camera 0 inner / 1 outer left / 2 outer right; RGBA8, 1..=4096 per side, <= 32 MiB | That camera's picture for the next load, see below. NULL clears just that camera. |
| int32_t zk_clear_camera_frame(int32_t camera) | 0/1/2 = one camera, -1 = all | Clears the picture(s): those cameras give black frames. |

## Region mapping

The explicit value is the console's own region list; the core codes are
0 JPN, 1 USA, 2 EUR, 3 AUS, 4 CHN, 5 KOR, 6 TWN (services/cfg.rs
REGION_* constants). cfg reports the number as-is; the region's localized data
and the automatic country rule follow the region the app picked. Language is a
separate setting and is not derived from the region.

## Right eye / 3D

zk_set_disable_right_eye(1) implements "force 3D off, left eye only" in two
places:

1. The loader forces the 3D slider the guest reads to 0 (the shared page), so a
   title that honors the slider never renders a second eye.
2. GSP's SetBufferSwap path (core System::set_framebuffer) drops the top
   screen's right-eye buffer address and clears the stereo bits of the
   framebuffer format. draws_in_3d() is then false: the runtime never reads a
   right-eye picture and the presenter stays on its StereoMode::Off path (the
   iOS presenter has no stereo mode at all today, so the picture shown is the
   left eye).

Boundary: the emulator does not skip individual right-eye **draw commands**.
A title that ignores the slider and draws its second eye anyway still pays for
those draws, but the result is never scanned out, read or presented. True
per-draw right-eye skipping would need to recognize the title's right-eye
render target in the PICA command stream and is not implemented in 0.5.0-beta1.
Titles that honor the slider (the usual case) do not draw the second eye at
all, which is where the saving comes from.

## Camera (three cameras, one picture each)

There is no physical-camera source. The app decodes a picture per camera (its
own Photos picker, a bundled sample, or "no picture" = black frames) and hands
the runtime RGBA8 frames. The three consoles cameras are set independently:

| App camera index (FFI) | Camera | Console index (core) |
|---|---|---|
| 0 | inner | 1 |
| 1 | outer left | 2 |
| 2 | outer right | 0 |

The console/cam-service order is outer right (0), inner (1), outer left (2);
the FFI indexes are the app's friendlier inner/outer-left/outer-right order and
the runtime maps them (see CAMERA_ORDER in src/settings.rs). A title capturing
from the inner camera gets the app's camera 0 picture, one capturing from the
outer left gets camera 1, and so on.

- zk_set_camera_frame(camera, rgba, w, h) copies the pixels inside the call
  (the app buffer is not kept), converts RGBA to the core RGB picture and stores
  it in that camera's pending slot. The next load gives the system a
  camera::Camera whose picture_for(console index) returns the right slot (the
  core trait's new picture_for defaults to picture() for frontends with one
  picture for all cameras; the iOS frontend implements it per camera). The cam
  service scales/fits each picture to the frame size and format the title asks
  for (centre cropped by Fit::Fill) and writes it into the title buffer at that
  camera's own frame rate.
- Limits (per camera): each side 1..=4096 and the RGBA frame at most 32 MiB;
  past that the call returns -1 and keeps that camera's previous picture. A
  zero-sized frame, an out-of-range camera index, or a NULL pointer: NULL clears
  just that camera (same as zk_clear_camera_frame(camera)).
- Independent slots: setting one camera leaves the others alone; a camera never
  set (or cleared) gives black frames for the titles capturing from it; with
  all three unset the system keeps the "no camera" source (the default) and
  every camera is black.
- Lifecycle: a picture stays that camera's picture across loads until replaced
  or cleared; pictures are stills, not video feeds. zk_clear_camera_frame(-1)
  clears all three.
- Setting camera 0 second or last does not change any other camera's slot; the
  mapping is fixed and independent of the order the app calls the setter.

## Texture dump (existing upstream switches, no new FFI)

Two upstream diagnostics already cover "dump the textures a title requests";
they need no new FFI:

- ZAKURO_TEXTURE_HASHES=&lt;file&gt; appends one line per texture first seen:
  width x height, format number, the cityhash of its bytes and of the rows
  Citra would upload. The launcher's texture_pack_coverage.py reads it.
- ZAKURO_DUMP_TEXTURES=&lt;folder&gt; saves the same texture as a Citra-named PNG
  (tex1_WxH_hash_fmt_mip0.png), scaled by ZAKURO_DUMP_SCALE (1..=8, default 1,
  clamped). The folder is created as needed.

Both are read once, when the first texture is recorded (a std::sync::OnceLock
inside the runtime), so the environment variable must be set **before the App
process starts** — an app-wide setenv at launch is fine (the shell's diagnostic
profiles do the same for ZAKURO_GPU_TIMES), changing it later has no effect and
a restart is needed to switch on/off or change the folder/scale. A path inside
the App's sandbox works: Documents (visible in Files/Finder, writable by the
App), or the app's Caches/Data directory; the runtime only needs the App to be
able to create/write it. Both switches are diagnostic builds' tools; they cost
a little on the first texture record each and are off unless set.

## Internal resolution

zk_set_render_scale now accepts 1..=10 (was 1..=4); 10 is 4000x2400, 100x the
pixels of 1x. The app should label high scales as expensive (GPU time and
memory); the setting is read while a system loads, like before.

## Logging

Each setter logs one line (for example zk_set_region: the next load reports
region 3 (explicit)), and zk_create logs one summary line only when something
differs from the defaults: zk_create: settings from the app: region 2, country
49, language 6, birthday 3/14, texture sampling linear, right eye off (3D
forced off), camera pictures: inner 640x480, outer left 640x480. A refused call logs the reason and sets
zk_last_error; a failed call leaves the previous setting in place.

## Tests (host, no ROM)

cargo test -p zakuro-ios settings: the region table and the override beating
the product code (loader test in the patched core), country/language/clock/
birthday reaching Config - including the automatic country rule in the cfg
service, texture sampling and the right eye reaching Config, the per-camera
frame mapping/copy/replace/single-clear/limits lifecycle, the right-eye
framebuffer drop and the
sampling override on the GPU filter, plus the existing render-scale tests
extended to 1..=10.
