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
| int32_t zk_set_new3ds(int32_t enabled) | 0 old 3DS (default), 1 New 3DS | Config.new3ds. The next load reports the New 3DS model (extra cores, faster clock, extra memory). |
| int32_t zk_set_camera_frame(int32_t camera, const uint8_t *rgba, uint32_t width, uint32_t height) | camera 0 inner / 1 outer left / 2 outer right; RGBA8, 1..=4096 per side, <= 32 MiB | That camera's picture, live, see below. NULL clears just that camera. |
| int32_t zk_clear_camera_frame(int32_t camera) | 0/1/2 = one camera, -1 = all | Clears the picture(s): those cameras give black frames, live. |
| int32_t zk_set_amiibo_path(const char *path) | path to a 540-byte dump, its folder holding keys.bin | Loads the user's own amiibo, live, see below. -1 on unreadable dump/wrong size/missing or bad keys/HMAC failure. |
| int32_t zk_clear_amiibo(void) | none | Removes the loaded amiibo, live (the next scan finds none). |
| int32_t zk_set_username(const char *name) | UTF-8, at most 10 UTF-16 code units | Config.username: cfg block 0x000A0000, the console Mii and any title showing the owner. -1 for NULL/non-UTF-8/too long (the previous name stays). |
| int32_t zk_set_mac(const char *mac) | six hex bytes as XX:XX:XX:XX:XX:XX, XX-XX-..., or 12 digits | Config.mac: the shared config page and the console Mii. Default 40:F4:07:00:00:01. -1 for a malformed MAC (the previous one stays). |
| uint64_t zk_console_id(void) | none | Read-only: the console id cfg block 0x00090000 reports (default 0x5A4B000000000001), for the app to display. |
| int32_t zk_set_play_coins(int32_t coins) | 0..=300 | Config.play_coins: written into the SharedExtdata gamecoin.dat titles read through fs (there is no ptm play-coin command). -1 outside the range. |
| int32_t zk_set_steps_per_hour(int32_t steps) | 0..=65535 | Config.steps_per_hour: ptm:u GetStepHistory answers it per hour, GetTotalStepCount 24 hours of it. -1 outside the range. |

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
  (the app buffer is not kept), converts RGBA to the core RGB picture and
  replaces that camera's slot in a process-wide, shared store. Every load gets a
  camera::Camera whose picture_for(console index) reads that store, so the
  change shows up on a running title's **next camera capture**, no reload
  needed (the cam service scales/fits it to the frame size and format the title
  asks for, centre cropped by Fit::Fill, and writes it into the title buffer at
  that camera's own frame rate). A title reads the latest frame every time it
  captures, which is what makes a phone camera feed live.
- Limits (per camera): each side 1..=4096 and the RGBA frame at most 32 MiB;
  past that the call returns -1 and keeps that camera's previous picture. A
  zero-sized frame, an out-of-range camera index, or a NULL pointer: NULL clears
  just that camera (same as zk_clear_camera_frame(camera)).
- Independent slots: setting one camera leaves the others alone; a camera never
  set (or cleared) gives black frames for the titles capturing from it; with
  all three unset every camera is black (the "no camera" default).
- Lifecycle: live and shared across loads; a picture stays until replaced or
  cleared (zk_clear_camera_frame(-1) clears all three). Pictures are stills here:
  how often the app sends a new frame is up to the app, and the runtime never
  asks for one.
- Setting camera 0 second or last does not change any other camera's slot; the
  mapping is fixed and independent of the order the app calls the setter.

## New 3DS model

zk_set_new3ds(1) makes the next load report a New 3DS: the extra CPU cores,
the faster clock and the extra memory the console reports to titles. It is a
Config.new3ds value read at load, like the region; 0 (the default) reports the
old 3DS. The app's UI should note that a title may behave differently (some
titles run better, a few old ones are sensitive to the model), so the switch is
a compatibility option, not only a speed one.

## System profile: username, MAC, device id, play coins and steps

These are the console's own identity values and the counters a home menu keeps.
All of them are process-wide, apply to the next zk_create /
zk_create_presented, and keep the runtime's previous defaults when the app never
sets them (so nothing changes for an app that ignores them). They only pick
values the guest reads; the AOT-only path is untouched.

- **Username** (zk_set_username): the owner's name as cfg block 0x000A0000
  reports it; the console's own Mii (the Mii selector's answer) uses the same
  name. Up to 10 UTF-16 code units, the console's limit; a longer name, NULL or
  non-UTF-8 text is refused and the previous name stays. The default is
  "Zakuro".
- **MAC address** (zk_set_mac): the shared config page (0x60) and the console
  Mii report it; games only display or hash it. Six hex bytes, accepted as
  XX:XX:XX:XX:XX:XX, XX-XX-... or 12 digits; the default is the pinned core's
  old hardcoded 40:F4:07:00:00:01.
- **Device id** (zk_console_id, read-only): the number cfg block 0x00090000
  hands out and local wireless uses to tell consoles apart,
  0x5A4B000000000001 in this runtime. There is no setter: the app displays it.
- **Play coins** (zk_set_play_coins, 0..=300): written into the SharedExtdata
  archive 0xf000000b's gamecoin.dat (20 bytes: magic 0x4F00, coins, coins taken
  today, steps at the last coin, the day's steps, date). The console's PTM
  service has no play-coin command (3dbrew PTM Services lists only pedometer,
  battery, shell, alarm and play-history commands), so the file is how titles
  see coins. The runtime refreshes it from the app's setting whenever a title
  opens that archive, so the next load sees the new count. The file format is
  the console's (see 3dbrew: Extdata, shared extdata 0xf000000b).
- **Steps** (zk_set_steps_per_hour, 0..=65535): ptm:u GetStepHistory (0x000B)
  answers the value for every hour asked, and GetTotalStepCount (0x000C) 24
  hours of it (saturating u32). GetStepHistoryEntry (0x000A) and
  GetStepHistoryAll (0x000F) are not implemented (they are not on the path
  titles use for the normal pedometer reads); this is noted in the handoff.
  The default 0 keeps the old "couch potato" answers.

The gamecoin.dat steps fields are the day's total (steps per hour times 24),
matching what the pedometer commands report.

## Amiibo (user's own dump and keys only)

The 3DS has no separate nfp service: the NFP/amiibo API is the **nfc:u**
service (9.3.0-X command set), and the NFC module does the tag crypto. That is
what this runtime emulates (patch 0031): the tag commands, the tag HMAC check,
AES-CTR app-data encryption and the app data open/read/write flow.

What the app hands over: a 540-byte dump in one of two forms.

1. **A full decrypted dump (needs no keys)**: amiitool's `-d` output, or a
   wumiibo-compatible full decrypted file. It is the 520-byte internal plaintext
   followed by the tag's last configuration pages (540 bytes total; the UID and
   identity block are already plaintext). The runtime recognises it by the
   page-4 magic 0xA5 at 0x28 and the identification block's format version 0x02
   at 0x1E3, loads it directly and never needs a key. The decrypted file can be
   produced on the user's PC with amiitool and the user's own retail keys, or
   obtained from the user's own decrypted amiibo material; nothing secret is
   read by the runtime here. App-data writes a title makes stay on the
   in-memory tag for the session (there is no encrypted dump to re-pack).
2. **A wumiibo identity-only ("generic") dump (needs no keys)**: a 540-byte
   file with almost everything zero, the marker 0x0FE0 at 0x02 and the
   identity block (format version 2) at 0x1DC, and no page-4 magic, UID,
   appdata or settings. This is what wumiibo's generic bins carry: just the
   amiibo's identity. The runtime generates the random UID wumiibo would, keeps
   appdata/settings zero (a title can initialize them) and recognises the form
   strictly (marker + a real identity + every other byte zero), so an encrypted
   dump or an arbitrary file is still refused.
3. **A retail (encrypted) dump plus `keys.bin`** in the same folder: the
   user's own console's amiibo keys in amiitool's 160-byte retail format (the
   data master block of 80 bytes, then the tag block of 80), either raw or as
   320 hex characters (whitespace is ignored). The runtime verifies the tag and
   data HMACs before loading; writes are re-signed and re-encrypted into the
   in-memory dump for the session. The app does not parse either file; it
   passes the dump path.

**The repository, the build and this runtime never contain amiibo keys** and
never download them: a retail 540-byte dump is encrypted, and the console's NFC
module uses Nintendo's amiibo master keys to derive a tag's AES/HMAC keys (see
3dbrew: NFC:LoadAmiiboData, Process_Services_PXI, Amiibo). With no keys the
decrypted form above is the way to use an amiibo; otherwise the runtime refuses
instead of making something up:

- no keys file and the dump is neither decrypted form: zk_set_amiibo_path
  returns -1 and logs "no amiibo keys ... and the dump is not a decrypted
  (amiitool -d or wumiibo identity-only) format" (the App shows: this needs
  your own key file or a decrypted dump);
- malformed keys file: -1 and the parse reason;
- wrong keys or a damaged retail dump: -1 and "the dump does not verify" (the
  tag HMAC or data HMAC failed);
- no amiibo loaded at all: the NFC service scans but never finds a tag, which is
  how a title shows "no amiibo" (no fake tag ever appears).

Once loaded, the tag is live for running titles: a title that is scanning finds
it on its next scan, and zk_clear_amiibo takes it away the same way. The tag
data is read into memory; app-data writes a title makes through the amiibo API
stay on the in-memory tag for the session (UpdateStoredAmiiboData re-signs and
re-encrypts it), and the App's dump file is not modified. The app should also
stop the camera/keep the tag loaded while the title is in its amiibo menu; the
runtime has no separate "tag removed" notification beyond the NFC out-of-range
event.

Status: the protocol, the crypto and the decrypted-dump path are implemented and
unit-tested with synthetic keys and tags; real-dump/real-game validation needs a
user's dump (decrypted, or retail plus their own key file) and a game, and is
done by QA. Writes are session-only for both forms (above).

### Testing an amiibo build yourself

Put the dump in a folder (for example the App's Documents/Amiibo); add
`keys.bin` next to it only for a retail dump. Call zk_set_amiibo_path with the
dump's path before/while a title runs, and watch the stderr log line
"zk_set_amiibo_path: loaded an amiibo (UID ...)" (a decrypted dump also logs
that it needs no keys). Without a second real game+amiibo combination the
runtime side is verified by the synthetic unit tests only.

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
service, texture sampling and the right eye reaching Config, the New 3DS switch
reaching Config, username/MAC/device id and play coins/steps reaching Config
(and their invalid-value errors), the per-camera frame mapping/copy/replace/single-clear/limits
lifecycle plus the live-frame test (a camera source made before the frames sees
them without a reload), the amiibo dump+keys load and live clear (synthetic keys
and tags only, never real ones), path/dump/keys/HMAC error reporting, the
right-eye framebuffer drop and the sampling override on the GPU filter, plus the
existing render-scale tests extended to 1..=10. The patched core also has the
nfc:u crypto/tag tests (a synthetic tag packs and unpacks, a damaged tag or
wrong keys do not verify) and the tag-info/identification field tests:
cargo test -p zakuro-core --lib services::nfc.
