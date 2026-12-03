//! The console settings the app Settings pages set: region, country, language,
//! clock, birthday, texture sampling, right-eye rendering and the camera picture.
//!
//! Each setting is stored here (process-wide, like the renderer switches) and
//! folded into the Config of the next zk_create or zk_create_presented; a system
//! already loaded keeps what it started with. The exception is the camera: the
//! per-camera pictures are a live shared source, so zk_set_camera_frame changes
//! the frame the next camera read of a running title sees, no reload needed. The
//! FFI contract and the value tables are in ios/zakuro-ios/docs/system-settings.md
//! and ios/ZakuroBridge.h.
//!
//! The defaults are the console own and change nothing an app does not set:
//! region from the title product code, country from that region, language
//! English, the device clock, birthday 1/1, texture sampling as the game asks,
//! the right eye as the title draws it and no camera (black frames).
//!
//! None of this touches the AOT path: the settings only pick values the guest
//! reads (cfg blocks, the shared page) or the renderer samples with, and the
//! camera is a picture the app gave; no interpreter or JIT path is involved.

use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};

use zakuro_core::amiibo;
use zakuro_core::camera::{self, Camera, Fit, Picture};
use zakuro_core::services::cfg;
use zakuro_core::Config;

/// The largest camera picture side accepted: the app decodes and hands over
/// RGBA, and a 4096 side already covers any frame size a 3DS camera asks for.
pub(crate) const MAX_CAMERA_SIDE: u32 = 4096;
/// The most RGBA bytes a camera frame may take (32 MiB, 8 Megapixels).
pub(crate) const MAX_CAMERA_RGBA_BYTES: usize = 32 * 1024 * 1024;

/// The settings an app set, in the core own value ranges: region is an explicit
/// services::cfg::REGION_* code, country 0 means "from the region", clock none
/// means the device clock and camera none means the "no camera" source (black
/// frames).
#[derive(Clone)]
struct Pending {
    region: Option<u8>,
    country: u8,
    language: u8,
    clock: Option<u64>,
    birthday: (u8, u8),
    texture_sampling: u8,
    disable_right_eye: bool,
    /// the console model the next load reports: old 3DS or New 3DS
    new3ds: bool,
    /// the console owner name, none keeps the runtime's default
    username: Option<String>,
    /// the console MAC address, none keeps the runtime's default
    mac: Option<[u8; 6]>,
    /// play coins written into the shared extra data's gamecoin.dat
    play_coins: u16,
    /// steps the pedometer history reports for every hour
    steps_per_hour: u16,
    /// the console id zk_console_id reports
    console_id: u64,
}

impl Pending {
    const fn new() -> Pending {
        Pending {
            region: None,
            country: 0,
            language: cfg::LANGUAGE_ENGLISH,
            clock: None,
            birthday: (1, 1),
            texture_sampling: 0,
            disable_right_eye: false,
            new3ds: false,
            username: None,
            mac: None,
            play_coins: 42,
            steps_per_hour: 0,
            console_id: 0x5A4B_0000_0000_0001,
        }
    }
}

/// The pending settings; a lock so the app serial queue and the load agree.
static PENDING: Mutex<Pending> = Mutex::new(Pending::new());

/// Runs f on the pending settings, recovering a poisoned lock (no panic across FFI).
fn with_pending<T>(f: impl FnOnce(&mut Pending) -> T) -> T {
    match PENDING.lock() {
        Ok(mut pending) => f(&mut pending),
        Err(poisoned) => f(&mut poisoned.into_inner()),
    }
}

/// Stores the settings in the config of a load that is about to start.
pub(crate) fn apply(config: &mut Config) {
    let pending = with_pending(|pending| pending.clone());
    config.region_override = pending.region;
    config.country = pending.country;
    config.language = pending.language;
    config.clock = pending.clock;
    config.birthday = pending.birthday;
    config.texture_sampling = pending.texture_sampling;
    config.disable_right_eye = pending.disable_right_eye;
    config.new3ds = pending.new3ds;
    if let Some(username) = pending.username {
        config.username = username;
    }
    if let Some(mac) = pending.mac {
        config.mac = mac;
    }
    config.play_coins = pending.play_coins;
    config.steps_per_hour = pending.steps_per_hour;
    config.console_id = pending.console_id;
}

/// The camera a zk_set_camera_frame / zk_clear_camera_frame index names, as the
/// console's camera index: the app counts 0 inner, 1 outer left, 2 outer right,
/// the console puts outer right first.
const CAMERA_ORDER: [usize; 3] = [1, 2, 0];
const CAMERA_NAMES: [&str; 3] = ["inner", "outer left", "outer right"];

/// The console camera index a zk_set_camera_frame index names, or the reason it
/// names none.
fn camera_slot(camera: i32) -> Result<usize, String> {
    usize::try_from(camera)
        .ok()
        .filter(|camera| *camera < CAMERA_ORDER.len())
        .map(|camera| CAMERA_ORDER[camera])
        .ok_or_else(|| format!("camera {camera} is not 0 (inner), 1 (outer left) or 2 (outer right)"))
}

/// The live per-camera pictures, by the console's camera index: 0 outer right,
/// 1 inner, 2 outer left. zk_set_camera_frame replaces one slot and a running
/// title's camera source reads the new picture on its next capture.
static CAMERAS: Mutex<[Option<Arc<Picture>>; 3]> = Mutex::new([None, None, None]);

/// Runs f on the live camera slots, recovering a poisoned lock.
fn with_cameras<T>(f: impl FnOnce(&mut [Option<Arc<Picture>>; 3]) -> T) -> T {
    match CAMERAS.lock() {
        Ok(mut pictures) => f(&mut pictures),
        Err(poisoned) => f(&mut poisoned.into_inner()),
    }
}

/// The camera source of a load: live, per camera. It reads the shared slots each
/// time a title captures, so zk_set_camera_frame / zk_clear_camera_frame take
/// effect on an already running system's next frame; a slot the app never set
/// (or cleared) is the "no camera" source, black frames.
pub(crate) struct Cameras;

impl Camera for Cameras {
    fn capturing(&mut self, _on: bool) {}

    /// the inner camera's picture, the one a frontend with a single picture shows
    fn picture(&mut self) -> Option<Arc<Picture>> {
        with_cameras(|pictures| pictures[CAMERA_ORDER[0]].clone())
    }

    fn picture_for(&mut self, camera: usize) -> Option<Arc<Picture>> {
        with_cameras(|pictures| pictures.get(camera).and_then(|picture| picture.clone()))
    }
}

/// The camera source every load gets: with no frame set it serves black frames,
/// and frames set while the title runs show up without a reload.
pub(crate) fn camera_source() -> Cameras {
    Cameras
}

/// One line naming the cameras the app set pictures for, for the load log.
pub(crate) fn camera_summary() -> String {
    let pictures = with_cameras(|pictures| pictures.clone());
    let mut set: Vec<String> = Vec::new();
    for (camera, picture) in pictures.iter().enumerate() {
        if let Some(picture) = picture {
            set.push(format!("{} {}x{}", CAMERA_NAMES[CAMERA_ORDER.iter().position(|core| *core == camera).unwrap_or(0)], picture.width, picture.height));
        }
    }
    if set.is_empty() {
        "none (black frames)".to_owned()
    } else {
        set.join(", ")
    }
}

/// Logs the settings that differ from the defaults, so a device log shows what
/// the app asked for without one line per setter on every launch.
pub(crate) fn log_applied() {
    let pending = with_pending(|pending| pending.clone());
    let mut parts: Vec<String> = Vec::new();
    if let Some(region) = pending.region {
        parts.push(format!("region {region}"));
    }
    if pending.country != 0 {
        parts.push(format!("country {}", pending.country));
    }
    if pending.language != cfg::LANGUAGE_ENGLISH {
        parts.push(format!("language {}", pending.language));
    }
    if let Some(clock) = pending.clock {
        parts.push(format!("clock {clock} ms since 1900"));
    }
    if pending.birthday != (1, 1) {
        parts.push(format!("birthday {}/{}", pending.birthday.0, pending.birthday.1));
    }
    if pending.texture_sampling != 0 {
        parts.push(format!("texture sampling {}", sampling_name(pending.texture_sampling)));
    }
    if pending.disable_right_eye {
        parts.push("right eye off (3D forced off)".to_owned());
    }
    let cameras = camera_summary();
    if !cameras.starts_with("none") {
        parts.push(format!("camera pictures: {cameras}"));
    }
    if pending.new3ds {
        parts.push("New 3DS model".to_owned());
    }
    if let Some(username) = &pending.username {
        parts.push(format!("username {username}"));
    }
    if let Some(mac) = pending.mac {
        parts.push(format!("MAC {}", format_mac(&mac)));
    }
    if pending.play_coins != 42 {
        parts.push(format!("play coins {}", pending.play_coins));
    }
    if pending.steps_per_hour != 0 {
        parts.push(format!("steps per hour {}", pending.steps_per_hour));
    }
    if !parts.is_empty() {
        eprintln!("zk_create: settings from the app: {}", parts.join(", "));
    }
}

/// The name the log and docs use for a texture sampling mode.
fn sampling_name(mode: u8) -> &'static str {
    match mode {
        1 => "nearest",
        2 => "linear",
        _ => "game's own",
    }
}

/// The core region a zk_set_region value selects, none for "automatic" (the
/// title product code picks it).
fn region_override(region: i32) -> Result<Option<u8>, String> {
    Ok(match region {
        0 => None,
        1 => Some(cfg::REGION_JAPAN),
        2 => Some(cfg::REGION_USA),
        3 => Some(cfg::REGION_EUROPE),
        4 => Some(cfg::REGION_AUSTRALIA),
        5 => Some(cfg::REGION_CHINA),
        6 => Some(cfg::REGION_KOREA),
        7 => Some(cfg::REGION_TAIWAN),
        other => return Err(format!("region {other} is not 0 (auto) through 7 (Taiwan)")),
    })
}

/// Sets the console region the next load reports: 0 automatic (the title
/// product code), 1 Japan, 2 America, 3 Europe, 4 Australia, 5 China, 6 Korea,
/// 7 Taiwan. Returns 0, or -1 for a value past that with the reason in
/// zk_last_error.
#[no_mangle]
pub extern "C" fn zk_set_region(region: i32) -> i32 {
    match region_override(region) {
        Ok(explicit) => {
            with_pending(|pending| pending.region = explicit);
            eprintln!(
                "zk_set_region: the next load reports region {region} ({})",
                if region == 0 { "automatic, the title's product code" } else { "explicit" }
            );
            0
        }
        Err(message) => {
            let message = format!("zk_set_region: {message}");
            eprintln!("{message}");
            crate::set_last_error(message);
            -1
        }
    }
}

/// Sets the country code cfg reports: 0 automatic (49 United States when the
/// region is America, else 110 United Kingdom), or the country code (the list
/// is the app's; it goes to the titles as cfg gives it). Returns 0, or -1 when
/// the value is not 0..=255.
#[no_mangle]
pub extern "C" fn zk_set_country(country: i32) -> i32 {
    if !(0..=255).contains(&country) {
        let message = format!("zk_set_country: {country} is not a country code 0..=255");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.country = country as u8);
    eprintln!(
        "zk_set_country: the next load reports country {country} ({})",
        if country == 0 { "automatic, from the region" } else { "explicit" }
    );
    0
}

/// Sets the console language the next load reports: 0 Japanese, 1 English,
/// 2 French, 3 German, 4 Italian, 5 Spanish, 6 Chinese (simplified), 7 Korean,
/// 8 Dutch, 9 Portuguese, 10 Russian, 11 Chinese (traditional). Returns 0, or
/// -1 for a value outside 0..=11.
#[no_mangle]
pub extern "C" fn zk_set_language(language: i32) -> i32 {
    if !(0..=11).contains(&language) {
        let message = format!("zk_set_language: {language} is not a console language 0..=11");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.language = language as u8);
    eprintln!("zk_set_language: the next load reports language {language}");
    0
}

/// Sets the console clock the next load starts at, in milliseconds since 1900:
/// negative values use the device clock (the default), zero or more pins it, so
/// a run can repeat exactly. Returns 0.
#[no_mangle]
pub extern "C" fn zk_set_clock(millis_since_1900: i64) -> i32 {
    if millis_since_1900 < 0 {
        with_pending(|pending| pending.clock = None);
        eprintln!("zk_set_clock: the next load uses the device clock");
    } else {
        let clock = millis_since_1900 as u64;
        with_pending(|pending| pending.clock = Some(clock));
        eprintln!("zk_set_clock: the next load starts at {clock} ms since 1900");
    }
    0
}

/// Sets the birthday cfg reports, month 1..=12 and day 1..=31 (the default is
/// 1/1). Returns 0, or -1 for a value out of range.
#[no_mangle]
pub extern "C" fn zk_set_birthday(month: i32, day: i32) -> i32 {
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        let message = format!("zk_set_birthday: {month}/{day} is not month 1..=12, day 1..=31");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.birthday = (month as u8, day as u8));
    eprintln!("zk_set_birthday: the next load reports birthday {month}/{day}");
    0
}

/// Sets how the host GPU samples the title textures: 0 as the game asks (the
/// default), 1 nearest (point sampling), 2 linear (bilinear filtering). The
/// texture pack own pictures keep their filtering (patches 0023-0029 are not
/// affected). Returns 0, or -1 for a mode outside 0..=2.
#[no_mangle]
pub extern "C" fn zk_set_texture_sampling(mode: i32) -> i32 {
    if !(0..=2).contains(&mode) {
        let message = format!("zk_set_texture_sampling: {mode} is not 0 (game), 1 (nearest) or 2 (linear)");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.texture_sampling = mode as u8);
    eprintln!("zk_set_texture_sampling: the next load samples textures {}", sampling_name(mode as u8));
    0
}

/// Keeps the right eye picture out of the next load and forces 3D off as the
/// title sees it: the GSP top screen right-eye buffer is never scanned out and
/// the 3D slider reads 0, so only the left eye shows and the presenter stays on
/// its StereoMode::Off path. A title that ignores the slider and draws a second
/// eye still has its commands run, but its picture is never read or shown; true
/// per-draw right-eye skipping is not implemented. Returns 0.
#[no_mangle]
pub extern "C" fn zk_set_disable_right_eye(enabled: i32) -> i32 {
    let enabled = enabled != 0;
    with_pending(|pending| pending.disable_right_eye = enabled);
    eprintln!(
        "zk_set_disable_right_eye: the next load {}",
        if enabled { "keeps the right eye out (3D forced off; only the left eye shows)" } else { "renders the 3D the title draws" }
    );
    0
}

/// Sets the console model the next load reports: 0 old 3DS (the default),
/// 1 New 3DS. New 3DS mode turns on the extra CPU cores, the faster clock and the
/// extra memory the console reports to titles; it applies to the next load only.
/// Returns 0.
#[no_mangle]
pub extern "C" fn zk_set_new3ds(enabled: i32) -> i32 {
    let enabled = enabled != 0;
    with_pending(|pending| pending.new3ds = enabled);
    eprintln!(
        "zk_set_new3ds: the next load reports {}",
        if enabled { "New 3DS (extra cores, faster clock, extra memory)" } else { "old 3DS" }
    );
    0
}

/// The MAC the runtime reports when the app never set one: the value the
/// pinned core always used (games only show or hash it).
const DEFAULT_MAC: [u8; 6] = [0x40, 0xF4, 0x07, 0x00, 0x00, 0x01];

/// Formats a MAC as the App's setting page shows it.
fn format_mac(mac: &[u8; 6]) -> String {
    format!("{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5])
}

/// Parses the App's MAC text: six hex bytes separated by colons or dashes, or
/// twelve hex digits; returns the reason the text names no MAC.
fn parse_mac(text: &str) -> Result<[u8; 6], String> {
    let trimmed = text.trim();
    let compact: String = if trimmed.contains(':') || trimmed.contains('-') {
        trimmed.split([':', '-']).collect()
    } else {
        trimmed.to_owned()
    };
    if compact.len() != 12 {
        return Err(format!("MAC {text:?} is {} hex digits, not 12 (six bytes)", compact.len()));
    }
    let bytes = compact.as_bytes();
    let mut mac = [0u8; 6];
    for (i, byte) in mac.iter_mut().enumerate() {
        let pair = std::str::from_utf8(&bytes[i * 2..i * 2 + 2]).map_err(|_| format!("MAC {text:?} is not ASCII"))?;
        *byte = u8::from_str_radix(pair, 16).map_err(|_| format!("MAC {text:?} has a non-hex digit"))?;
    }
    Ok(mac)
}

/// Sets the console owner name the next load reports: cfg block 0x000A0000, the
/// console Mii and any title showing the owner use it. Up to 10 UTF-16 code
/// units (the console's limit); longer names, non-UTF-8 text or NULL are refused
/// and the previous name stays. Returns 0, or -1 with the reason in
/// zk_last_error.
#[no_mangle]
pub extern "C" fn zk_set_username(name: *const std::os::raw::c_char) -> i32 {
    if name.is_null() {
        let message = "zk_set_username: the name is NULL".to_owned();
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    // SAFETY: the caller promises a NUL-terminated string for the length of the call
    let name = match unsafe { std::ffi::CStr::from_ptr(name) }.to_str() {
        Ok(text) => text,
        Err(_) => {
            let message = "zk_set_username: the name is not UTF-8".to_owned();
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    let units = name.encode_utf16().count();
    if units > 10 {
        let message = format!("zk_set_username: {units} UTF-16 units is more than the console's 10");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.username = Some(name.to_owned()));
    eprintln!("zk_set_username: the next load reports the owner's name {name:?}");
    0
}

/// Sets the console MAC address the next load reports (the shared config page
/// and the console Mii): six hex bytes as `XX:XX:XX:XX:XX:XX`, `XX-XX-...`
/// or twelve digits. The default is 40:F4:07:00:00:01. Returns 0, or -1 with
/// the reason in zk_last_error (the previous MAC stays).
#[no_mangle]
pub extern "C" fn zk_set_mac(mac: *const std::os::raw::c_char) -> i32 {
    if mac.is_null() {
        let message = "zk_set_mac: the MAC is NULL".to_owned();
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    // SAFETY: the caller promises a NUL-terminated string for the length of the call
    let text = match unsafe { std::ffi::CStr::from_ptr(mac) }.to_str() {
        Ok(text) => text,
        Err(_) => {
            let message = "zk_set_mac: the MAC is not UTF-8".to_owned();
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    match parse_mac(text) {
        Ok(mac) => {
            with_pending(|pending| pending.mac = Some(mac));
            eprintln!("zk_set_mac: the next load reports MAC {}", format_mac(&mac));
            0
        }
        Err(message) => {
            let message = format!("zk_set_mac: {message}");
            eprintln!("{message}");
            crate::set_last_error(message);
            -1
        }
    }
}

/// The console id the runtime reports: the value cfg block 0x00090000 hands out
/// and the local-wireless number a title shows as this console, 0x5A4B000000000001
/// unless the runtime was built with another. No setter: the App only shows it.
#[no_mangle]
pub extern "C" fn zk_console_id() -> u64 {
    with_pending(|pending| pending.console_id)
}

/// Sets the play coins the next load's shared extra data carries: 0-300 like
/// the console's limit. The runtime writes them into the SharedExtdata
/// `gamecoin.dat` a title reads through fs; there is no ptm play-coin command
/// on the console (3dbrew PTM services), so this reaches titles through that
/// file. Returns 0, or -1 for a value outside 0..=300.
#[no_mangle]
pub extern "C" fn zk_set_play_coins(coins: i32) -> i32 {
    if !(0..=300).contains(&coins) {
        let message = format!("zk_set_play_coins: {coins} is not 0..=300 (the console's play coin limit)");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.play_coins = coins as u16);
    eprintln!("zk_set_play_coins: the next load carries {coins} play coins");
    0
}

/// Sets the steps the next load's pedometer reports for every hour, 0-65535:
/// ptm:u GetStepHistory answers it per hour and GetTotalStepCount 24 hours of
/// it. Returns 0, or -1 for a value outside 0..=65535.
#[no_mangle]
pub extern "C" fn zk_set_steps_per_hour(steps: i32) -> i32 {
    if !(0..=65535).contains(&steps) {
        let message = format!("zk_set_steps_per_hour: {steps} is not 0..=65535");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    with_pending(|pending| pending.steps_per_hour = steps as u16);
    eprintln!("zk_set_steps_per_hour: the next load's pedometer reports {steps} steps per hour");
    0
}

/// Sets one camera's picture: camera 0 is the inner camera, 1 the outer left,
/// 2 the outer right (the console's camera order is outer right, inner, outer
/// left; the docs map it). RGBA8 pixels, width by height, copied here so the app
/// buffer only has to live for this call. The pictures are live: a title already
/// running reads the new one on its next camera capture, no reload needed, and
/// the next load starts with it too. A picture is fitted to the frame the title
/// asks for (centre cropped) and stays until replaced or cleared; a camera the
/// app sets none for gives black frames. Passing NULL clears just that camera.
/// Returns 0, or -1 for a camera index outside 0..=2, a zero-sized frame, a side
/// over 4096 or over 32 MiB RGBA, with the reason in zk_last_error.
#[no_mangle]
pub extern "C" fn zk_set_camera_frame(camera: i32, rgba: *const u8, width: u32, height: u32) -> i32 {
    let slot = match camera_slot(camera) {
        Ok(slot) => slot,
        Err(message) => {
            let message = format!("zk_set_camera_frame: {message}");
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    if rgba.is_null() {
        return zk_clear_camera_frame(camera);
    }
    if width == 0 || height == 0 || width > MAX_CAMERA_SIDE || height > MAX_CAMERA_SIDE {
        let message = format!("zk_set_camera_frame: {width}x{height} is not a camera picture (1..={MAX_CAMERA_SIDE} per side)");
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    let Some(pixels) = (width as usize).checked_mul(height as usize) else {
        let message = "zk_set_camera_frame: the picture size overflows".to_owned();
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    };
    let Some(bytes) = pixels.checked_mul(4) else {
        let message = "zk_set_camera_frame: the picture size overflows".to_owned();
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    };
    if bytes > MAX_CAMERA_RGBA_BYTES {
        let message = format!(
            "zk_set_camera_frame: {width}x{height} RGBA is {bytes} bytes, past the {MAX_CAMERA_RGBA_BYTES} byte frame limit"
        );
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    // SAFETY: the FFI contract says rgba points at width * height * 4 readable
    // RGBA8 bytes, and the copy is taken inside this call; the pointer is not kept.
    let data = unsafe { std::slice::from_raw_parts(rgba, bytes) };
    let mut rgb = Vec::with_capacity(pixels * 3);
    for pixel in data.chunks_exact(4) {
        rgb.extend_from_slice(&pixel[..3]);
    }
    let picture = Picture { width, height, rgb, fit: Fit::Fill };
    with_cameras(|pictures| pictures[slot] = Some(Arc::new(picture)));
    eprintln!(
        "zk_set_camera_frame: the {} camera now shows a {width}x{height} picture (next frame of a running title included)",
        CAMERA_NAMES[usize::try_from(camera).unwrap_or(0)]
    );
    0
}

/// Clears the camera picture(s) the next load sees: camera 0 inner, 1 outer
/// left, 2 outer right, or -1 for all of them. A cleared camera gives black
/// frames (the "no camera" source, the default). Returns 0, or -1 for a camera
/// index outside -1..=2.
#[no_mangle]
pub extern "C" fn zk_clear_camera_frame(camera: i32) -> i32 {
    if camera == -1 {
        with_cameras(|pictures| *pictures = [None, None, None]);
        eprintln!("zk_clear_camera_frame: every camera now gives black frames (a running title included)");
        return 0;
    }
    let slot = match camera_slot(camera) {
        Ok(slot) => slot,
        Err(message) => {
            let message = format!("zk_clear_camera_frame: {message}");
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    with_cameras(|pictures| pictures[slot] = None);
    eprintln!(
        "zk_clear_camera_frame: the {} camera now gives black frames (a running title included)",
        CAMERA_NAMES[usize::try_from(camera).unwrap_or(0)]
    );
    0
}

/// The App's live amiibo tag: the dump and the user's own keys, read into
/// memory when zk_set_amiibo_path runs. A loaded system shares this store, so
/// loading or clearing a tag takes effect the next time the NFC service looks
/// (a new scan or a tag already in range). No key material is ever logged.
static AMIIBO: OnceLock<Arc<Mutex<Option<amiibo::Tag>>>> = OnceLock::new();

/// The shared amiibo store every load gets.
pub(crate) fn amiibo_store() -> &'static Arc<Mutex<Option<amiibo::Tag>>> {
    AMIIBO.get_or_init(|| Arc::new(Mutex::new(None)))
}

/// Runs f on the amiibo store, recovering a poisoned lock.
fn with_amiibo<T>(f: impl FnOnce(&mut Option<amiibo::Tag>) -> T) -> T {
    let store = amiibo_store();
    match store.lock() {
        Ok(mut guard) => f(&mut guard),
        Err(poisoned) => f(&mut poisoned.into_inner()),
    }
}

/// The keys file the App puts next to the dump: the amiitool `retail.bin`
/// format (160 raw bytes: the data master block, then the tag block), or the
/// same 160 bytes as hexadecimal text. It never leaves the device and is never
/// logged.
fn keys_path_for(dump: &std::path::Path) -> PathBuf {
    dump.parent().unwrap_or_else(|| std::path::Path::new(".")).join("keys.bin")
}

/// Parses the keys file: 160 raw bytes, or hex text with optional whitespace.
fn parse_keys(bytes: &[u8]) -> Result<amiibo::Keys, String> {
    if bytes.len() == amiibo::KEYS_SIZE {
        return amiibo::Keys::from_bytes(bytes).map_err(|error| error.to_string());
    }
    let text = std::str::from_utf8(bytes).map_err(|_| "the keys file is neither 160 raw bytes nor hexadecimal text".to_owned())?;
    let compact: String = text.chars().filter(|c| !c.is_ascii_whitespace()).collect();
    let compact = compact.strip_prefix("0x").unwrap_or(&compact).to_owned();
    if compact.len() != amiibo::KEYS_SIZE * 2 {
        return Err(format!(
            "the keys file is {} characters of hex, not {} (160 raw bytes)",
            compact.len(),
            amiibo::KEYS_SIZE * 2
        ));
    }
    let mut raw = Vec::with_capacity(amiibo::KEYS_SIZE);
    let digits = compact.as_bytes();
    for pair in digits.chunks_exact(2) {
        let high = (pair[0] as char).to_digit(16).ok_or_else(|| "the keys file has a non-hex character".to_owned())?;
        let low = (pair[1] as char).to_digit(16).ok_or_else(|| "the keys file has a non-hex character".to_owned())?;
        raw.push((high << 4 | low) as u8);
    }
    amiibo::Keys::from_bytes(&raw).map_err(|error| error.to_string())
}

/// Sets the amiibo the NFC service reads: a 540-byte retail dump the App picked
/// from the user's own collection, plus the user's own key file next to it
/// (`keys.bin`: amiitool's 160-byte retail key file, raw or hex). Both are read
/// into memory here; loading or clearing takes effect while a title runs (the
/// next scan, or the tag already in range). Writes a title makes are kept on the
/// in-memory tag for the session, the App's file is not modified. Returns 0, or
/// -1 (the previous tag stays) for a missing/unreadable/short dump, missing or
/// malformed keys, or a tag whose HMACs do not verify, with the reason in
/// zk_last_error.
///
/// # Safety
///
/// `path` must be a NUL-terminated UTF-8 string, or NULL.
#[no_mangle]
pub extern "C" fn zk_set_amiibo_path(path: *const std::os::raw::c_char) -> i32 {
    if path.is_null() {
        let message = "zk_set_amiibo_path: the path is NULL".to_owned();
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    // SAFETY: the caller promises a NUL-terminated string for the length of the call
    let path = match unsafe { std::ffi::CStr::from_ptr(path) }.to_str() {
        Ok(text) => PathBuf::from(text),
        Err(_) => {
            let message = "zk_set_amiibo_path: the path is not UTF-8".to_owned();
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    let dump_bytes = match std::fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) => {
            let message = format!("zk_set_amiibo_path: cannot read {}: {error}", path.display());
            eprintln!("{message}");
            crate::set_last_error(message);
            return -1;
        }
    };
    if dump_bytes.len() != amiibo::TAG_SIZE {
        let message = format!(
            "zk_set_amiibo_path: {} is {} bytes, not a 540-byte NTAG215 dump",
            path.display(),
            dump_bytes.len()
        );
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    }
    let mut dump = [0u8; amiibo::TAG_SIZE];
    dump.copy_from_slice(&dump_bytes);
    let keys_path = keys_path_for(&path);
    // two input forms, same runtime tag: a retail NTAG215 dump with the user's
    // keys.bin next to it, or an already decrypted dump (amiitool -d /
    // wumiibo-compatible) that needs no keys at all
    let mut tag = if keys_path.exists() {
        let keys_bytes = match std::fs::read(&keys_path) {
            Ok(bytes) => bytes,
            Err(error) => {
                let message = format!("zk_set_amiibo_path: cannot read {}: {error}", keys_path.display());
                eprintln!("{message}");
                crate::set_last_error(message);
                return -1;
            }
        };
        let keys = match parse_keys(&keys_bytes) {
            Ok(keys) => keys,
            Err(error) => {
                let message = format!("zk_set_amiibo_path: {}: {error}", keys_path.display());
                eprintln!("{message}");
                crate::set_last_error(message);
                return -1;
            }
        };
        amiibo::Tag::new(dump, keys)
    } else if amiibo::looks_decrypted(&dump) {
        if amiibo::wumiibo_identity_only(&dump) {
            eprintln!(
                "zk_set_amiibo_path: {} is a wumiibo identity-only decrypted amiibo (no keys needed); it gets a random UID and zero appdata/settings",
                path.display()
            );
        } else {
            eprintln!(
                "zk_set_amiibo_path: {} is a decrypted amiibo dump (no keys needed), loaded as the live tag",
                path.display()
            );
        }
        amiibo::Tag::new_decrypted(dump)
    } else {
        let message = format!(
            "zk_set_amiibo_path: no amiibo keys at {} and the dump is not a decrypted (amiitool -d or wumiibo identity-only) format; \
             put the user's own keys.bin next to a retail dump, or use a decrypted dump",
            keys_path.display()
        );
        eprintln!("{message}");
        crate::set_last_error(message);
        return -1;
    };
    let uid = tag.uid();
    match tag.plaintext() {
        Ok(plain) => {
            eprintln!(
                "zk_set_amiibo_path: loaded an amiibo (UID {:02X}{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}, setup flag {:#04X}) from {}; it is live for running titles",
                uid[0], uid[1], uid[2], uid[3], uid[4], uid[5], uid[6], plain[amiibo::SETTINGS_AT], path.display()
            );
            with_amiibo(|store| *store = Some(tag));
            0
        }
        Err(error) => {
            let message = format!("zk_set_amiibo_path: the dump does not verify: {error}");
            eprintln!("{message}");
            crate::set_last_error(message);
            -1
        }
    }
}

/// Clears the App's amiibo: the NFC service stops finding a tag (a title that
/// already loaded it keeps using it until it goes out of range). Returns 0.
#[no_mangle]
pub extern "C" fn zk_clear_amiibo() -> i32 {
    with_amiibo(|store| *store = None);
    eprintln!("zk_clear_amiibo: no amiibo tag; the NFC service finds none until one is loaded again");
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dlc::test_lock;
    use zakuro_core::Config;

    /// Puts every setting back to its default, so one test values do not leak
    /// into the next (the tests run in parallel threads behind test_lock).
    fn reset() {
        with_pending(|pending| *pending = Pending::new());
        with_cameras(|pictures| *pictures = [None, None, None]);
        with_amiibo(|store| *store = None);
    }

    /// Folds the pending settings into a fresh Config, the way a load does.
    fn applied() -> Config {
        let mut config = Config::default();
        apply(&mut config);
        config
    }

    /// Copies the current thread last error, if any.
    fn last_error() -> Option<String> {
        let pointer = crate::zk_last_error();
        if pointer.is_null() {
            return None;
        }
        // SAFETY: the pointer belongs to the library and is valid until the next
        // error call on this thread; it is read immediately.
        Some(unsafe { std::ffi::CStr::from_ptr(pointer) }.to_string_lossy().into_owned())
    }

    #[test]
    fn region_values_map_to_the_core_codes() {
        let _guard = test_lock();
        reset();
        assert_eq!(zk_set_region(0), 0);
        assert_eq!(applied().region_override, None);
        for (value, core) in [
            (1, cfg::REGION_JAPAN),
            (2, cfg::REGION_USA),
            (3, cfg::REGION_EUROPE),
            (4, cfg::REGION_AUSTRALIA),
            (5, cfg::REGION_CHINA),
            (6, cfg::REGION_KOREA),
            (7, cfg::REGION_TAIWAN),
        ] {
            assert_eq!(zk_set_region(value), 0, "region {value}");
            assert_eq!(applied().region_override, Some(core), "region {value}");
        }
        crate::clear_last_error();
        assert_eq!(zk_set_region(8), -1);
        assert!(last_error().unwrap_or_default().contains("not 0 (auto) through 7"));
        // the failed call left the last good setting alone
        assert_eq!(applied().region_override, Some(cfg::REGION_TAIWAN));
        reset();
    }

    #[test]
    fn country_language_clock_and_birthday_reach_the_config() {
        let _guard = test_lock();
        reset();
        assert_eq!(zk_set_country(49), 0);
        assert_eq!(zk_set_language(6), 0);
        assert_eq!(zk_set_clock(1_234_567), 0);
        assert_eq!(zk_set_birthday(12, 31), 0);
        let config = applied();
        assert_eq!((config.country, config.language), (49, 6));
        assert_eq!(config.clock, Some(1_234_567));
        assert_eq!(config.birthday, (12, 31));
        // the defaults
        reset();
        let config = applied();
        assert_eq!(
            (config.country, config.language, config.clock, config.birthday),
            (0, cfg::LANGUAGE_ENGLISH, None, (1, 1))
        );
        // argument checks leave the setting alone
        assert_eq!(zk_set_country(-1), -1);
        assert_eq!(zk_set_country(256), -1);
        assert_eq!(zk_set_language(12), -1);
        assert_eq!(zk_set_birthday(0, 1), -1);
        assert_eq!(zk_set_birthday(1, 32), -1);
        assert_eq!(applied().country, 0);
        assert_eq!(zk_set_clock(-1), 0);
        assert_eq!(applied().clock, None);
        reset();
    }

    #[test]
    fn texture_sampling_and_the_right_eye_reach_the_config() {
        let _guard = test_lock();
        reset();
        assert_eq!((applied().texture_sampling, applied().disable_right_eye), (0, false));
        assert_eq!(zk_set_texture_sampling(1), 0);
        assert_eq!(zk_set_disable_right_eye(1), 0);
        let config = applied();
        assert_eq!((config.texture_sampling, config.disable_right_eye), (1, true));
        assert_eq!(zk_set_texture_sampling(2), 0);
        assert_eq!(applied().texture_sampling, 2);
        crate::clear_last_error();
        assert_eq!(zk_set_texture_sampling(3), -1);
        assert!(last_error().unwrap_or_default().contains("not 0 (game), 1 (nearest) or 2 (linear)"));
        assert_eq!(applied().texture_sampling, 2);
        assert_eq!(zk_set_disable_right_eye(0), 0);
        assert!(!applied().disable_right_eye);
        reset();
    }

    /// The app's camera index names a console camera: 0 inner, 1 outer left,
    /// 2 outer right; the console itself orders them outer right, inner, outer
    /// left, so the pictures land on the slots the cam service asks for and a
    /// frontend's picture() is the inner one.
    #[test]
    fn the_camera_frames_map_to_the_console_cameras() {
        let _guard = test_lock();
        reset();
        // the frontend a load gets, made before any frame: it must see later frames
        let mut frontend = camera_source();
        assert!(frontend.picture_for(0).is_none(), "no camera by default");
        // 2x2 red inner, 2x2 green outer right: RGBA in, RGB stored
        let red = [255, 0, 0, 255].repeat(4);
        let green = [0, 255, 0, 255].repeat(4);
        assert_eq!(zk_set_camera_frame(0, red.as_ptr(), 2, 2), 0, "inner");
        assert_eq!(zk_set_camera_frame(2, green.as_ptr(), 2, 2), 0, "outer right");
        // console order: 0 outer right (the app's camera 2), 1 inner (camera 0), 2 outer left (unset)
        assert_eq!(frontend.picture_for(0).map(|picture| picture.rgb[0]), Some(0), "outer right is green");
        assert_eq!(frontend.picture_for(1).map(|picture| picture.rgb[0]), Some(255), "inner is red");
        assert!(frontend.picture_for(2).is_none(), "outer left was not set");
        assert_eq!(frontend.picture().map(|picture| picture.rgb[0]), Some(255), "picture() is the inner camera");
        // replaced by the next one on the same camera; the others stay
        let blue = [10u8, 20, 30, 255];
        assert_eq!(zk_set_camera_frame(2, blue.as_ptr(), 1, 1), 0);
        assert_eq!(frontend.picture_for(0).map(|picture| (picture.width, picture.rgb.clone())), Some((1, vec![10, 20, 30])));
        assert_eq!(frontend.picture_for(1).map(|picture| picture.width), Some(2), "inner unchanged");
        assert_eq!(frontend.picture_for(0).map(|picture| picture.fit), Some(camera::Fit::Fill));
        reset();
    }

    /// live frames: the camera source a running title holds reads the frame sent
    /// after the load on its next capture, and a later frame replaces it, no
    /// reload of the system needed
    #[test]
    fn camera_frames_are_live_for_a_running_title() {
        let _guard = test_lock();
        reset();
        // the source a load installed; the app sends frames after the load
        let mut frontend = camera_source();
        assert!(frontend.picture_for(1).is_none(), "the inner camera starts black");
        let first = [1u8, 2, 3, 255];
        assert_eq!(zk_set_camera_frame(0, first.as_ptr(), 1, 1), 0);
        assert_eq!(frontend.picture_for(1).map(|picture| picture.rgb.clone()), Some(vec![1, 2, 3]), "the running title sees the frame without a reload");
        let second = [4u8, 5, 6, 255];
        assert_eq!(zk_set_camera_frame(0, second.as_ptr(), 1, 1), 0);
        assert_eq!(frontend.picture_for(1).map(|picture| picture.rgb.clone()), Some(vec![4, 5, 6]), "the next frame replaces it live");
        assert_eq!(zk_clear_camera_frame(0), 0);
        assert!(frontend.picture_for(1).is_none(), "a live clear gives black frames");
        reset();
    }

    /// three cameras set independently: one can be cleared alone, -1 clears all,
    /// and a NULL frame clears just its camera; the same live source sees it all
    #[test]
    fn one_camera_can_be_cleared_alone() {
        let _guard = test_lock();
        reset();
        let mut frontend = camera_source();
        let frame = [1u8, 2, 3, 255];
        for camera in 0..=2 {
            assert_eq!(zk_set_camera_frame(camera, frame.as_ptr(), 1, 1), 0, "camera {camera}");
        }
        for camera in 0..3 {
            assert!(frontend.picture_for(camera).is_some(), "camera {camera}");
        }
        // clear the app's camera 0 (inner, console 1) alone
        assert_eq!(zk_clear_camera_frame(0), 0);
        assert!(frontend.picture_for(1).is_none(), "inner cleared");
        assert!(frontend.picture_for(0).is_some(), "outer right stays");
        assert!(frontend.picture_for(2).is_some(), "outer left stays");
        assert!(frontend.picture().is_none(), "picture() was the inner camera");
        // NULL on one camera clears just that one
        assert_eq!(zk_set_camera_frame(0, frame.as_ptr(), 1, 1), 0);
        assert_eq!(zk_set_camera_frame(1, std::ptr::null(), 0, 0), 0);
        assert!(frontend.picture_for(2).is_none(), "outer left cleared by NULL");
        assert!(frontend.picture_for(1).is_some(), "inner back");
        // -1 clears all
        assert_eq!(zk_clear_camera_frame(-1), 0);
        for camera in 0..3 {
            assert!(frontend.picture_for(camera).is_none(), "camera {camera} cleared");
        }
        reset();
    }

    /// bad camera indexes and frame sizes are refused and leave the set pictures
    /// alone; blank frames come from the cameras the app set none for
    #[test]
    fn camera_arguments_are_checked() {
        let _guard = test_lock();
        reset();
        let mut frontend = camera_source();
        let single = [10u8, 20, 30, 255];
        let message = |expected: &str| last_error().unwrap_or_default().contains(expected);
        crate::clear_last_error();
        assert_eq!(zk_set_camera_frame(3, single.as_ptr(), 1, 1), -1);
        assert!(message("is not 0 (inner), 1 (outer left) or 2 (outer right)"));
        crate::clear_last_error();
        assert_eq!(zk_set_camera_frame(-2, single.as_ptr(), 1, 1), -1);
        assert!(message("is not 0 (inner)"));
        crate::clear_last_error();
        assert_eq!(zk_clear_camera_frame(3), -1);
        assert!(message("is not 0 (inner)"));
        crate::clear_last_error();
        assert_eq!(zk_clear_camera_frame(-2), -1);
        assert!(message("is not 0 (inner)"));
        // frame size checks
        crate::clear_last_error();
        assert_eq!(zk_set_camera_frame(0, single.as_ptr(), 0, 1), -1);
        assert!(message("is not a camera picture"));
        crate::clear_last_error();
        assert_eq!(zk_set_camera_frame(0, single.as_ptr(), MAX_CAMERA_SIDE + 1, 1), -1);
        assert!(message("is not a camera picture"));
        crate::clear_last_error();
        assert_eq!(zk_set_camera_frame(0, single.as_ptr(), MAX_CAMERA_SIDE, MAX_CAMERA_SIDE), -1);
        assert!(message("past the"));
        assert!(frontend.picture_for(1).is_none(), "a refused picture is not installed");
        // app camera 1 is outer left, console 2
        assert_eq!(zk_set_camera_frame(1, single.as_ptr(), 1, 1), 0);
        assert_eq!(frontend.picture_for(2).map(|picture| picture.width), Some(1));
        reset();
    }

    /// the New 3DS switch reaches Config.new3ds for the next load
    #[test]
    fn new3ds_reaches_the_config() {
        let _guard = test_lock();
        reset();
        assert!(!applied().new3ds, "old 3DS by default");
        assert_eq!(zk_set_new3ds(1), 0);
        assert!(applied().new3ds, "New 3DS for the next load");
        assert_eq!(zk_set_new3ds(0), 0);
        assert!(!applied().new3ds, "back to the old 3DS");
        reset();
    }

    /// the system profile settings reach Config, with the console defaults kept
    /// when the app never set them
    #[test]
    fn username_mac_and_console_id_reach_the_config() {
        let _guard = test_lock();
        reset();
        assert_eq!(applied().username, "Zakuro", "the runtime's default name");
        assert_eq!(applied().mac, DEFAULT_MAC, "the runtime's default MAC");
        assert_eq!(applied().console_id, 0x5A4B_0000_0000_0001);
        assert_eq!(zk_console_id(), 0x5A4B_0000_0000_0001, "the getter reports the value a load uses");

        let name = std::ffi::CString::new("Player").unwrap();
        assert_eq!(zk_set_username(name.as_ptr()), 0);
        assert_eq!(applied().username, "Player");

        // the console's 10 UTF-16 unit limit
        crate::clear_last_error();
        let long = std::ffi::CString::new("ABCDEFGHIJK").unwrap();
        assert_eq!(zk_set_username(long.as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("more than the console's 10"));
        assert_eq!(applied().username, "Player", "the refused name leaves the last one");

        crate::clear_last_error();
        assert_eq!(zk_set_username(std::ptr::null()), -1);
        assert!(last_error().unwrap_or_default().contains("NULL"));

        // six bytes, in the app's text forms
        for (text, expected) in [
            ("02:11:22:33:44:55", [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]),
            ("02-AA-bb-CC-dd-EE", [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]),
            ("001122334455", [0x00, 0x11, 0x22, 0x33, 0x44, 0x55]),
        ] {
            let mac = std::ffi::CString::new(text).unwrap();
            assert_eq!(zk_set_mac(mac.as_ptr()), 0, "MAC {text}");
            assert_eq!(applied().mac, expected, "MAC {text}");
        }
        for bad in ["02:11:22", "02:11:22:33:44:55:66", "02:11:22:33:44:GG", "zz1122334455"] {
            crate::clear_last_error();
            let mac = std::ffi::CString::new(bad).unwrap();
            assert_eq!(zk_set_mac(mac.as_ptr()), -1, "MAC {bad:?} is refused");
            assert!(!last_error().unwrap_or_default().is_empty());
        }
        crate::clear_last_error();
        assert_eq!(zk_set_mac(std::ptr::null()), -1);
        assert!(last_error().unwrap_or_default().contains("NULL"));
        // the previous good MAC is still what a load gets
        assert_eq!(applied().mac, [0x00, 0x11, 0x22, 0x33, 0x44, 0x55]);
        reset();
        assert_eq!(applied().mac, DEFAULT_MAC);
    }

    /// the play coins and steps reach Config, in the console's ranges
    #[test]
    fn play_coins_and_steps_reach_the_config() {
        let _guard = test_lock();
        reset();
        assert_eq!((applied().play_coins, applied().steps_per_hour), (42, 0), "the couch potato defaults");
        assert_eq!(zk_set_play_coins(300), 0);
        assert_eq!(zk_set_steps_per_hour(1500), 0);
        assert_eq!((applied().play_coins, applied().steps_per_hour), (300, 1500));
        assert_eq!(zk_set_play_coins(0), 0);
        assert_eq!(zk_set_steps_per_hour(65535), 0);
        assert_eq!((applied().play_coins, applied().steps_per_hour), (0, 65535));
        crate::clear_last_error();
        assert_eq!(zk_set_play_coins(301), -1);
        assert!(last_error().unwrap_or_default().contains("0..=300"));
        crate::clear_last_error();
        assert_eq!(zk_set_play_coins(-1), -1);
        assert!(last_error().unwrap_or_default().contains("0..=300"));
        crate::clear_last_error();
        assert_eq!(zk_set_steps_per_hour(65536), -1);
        assert!(last_error().unwrap_or_default().contains("65535"));
        crate::clear_last_error();
        assert_eq!(zk_set_steps_per_hour(-1), -1);
        assert_eq!((applied().play_coins, applied().steps_per_hour), (0, 65535), "refused values leave the last ones");
        reset();
        assert_eq!((applied().play_coins, applied().steps_per_hour), (42, 0));
    }

    /// Writes a synthetic (never real) amiibo dump and keys into a temp dir, the
    /// same way the App hands them over, and returns the dir and the dump path.
    fn synthetic_amiibo_files(name: &str, keys_as_hex: bool) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!("zk-amiibo-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("temp dir");
        let mut keys = [0u8; amiibo::KEYS_SIZE];
        for (i, byte) in keys.iter_mut().enumerate() {
            *byte = (i as u8).wrapping_mul(37).wrapping_add(11);
        }
        keys[31] = 0x10;
        keys[80 + 31] = 0x10;
        let mut plain = [0u8; amiibo::INTERNAL_SIZE];
        for (i, byte) in plain[amiibo::UID_AT..amiibo::UID_AT + 8].iter_mut().enumerate() {
            *byte = (i as u8) + 1;
        }
        plain[0x28] = 0xA5;
        plain[amiibo::SETTINGS_AT] = 0x30;
        plain[amiibo::SETTINGS_AT + 0x8A..amiibo::SETTINGS_AT + 0x8E].copy_from_slice(&0x10110E00u32.to_be_bytes());
        let parsed = amiibo::Keys::from_bytes(&keys).expect("synthetic keys");
        let mut dump = [0u8; amiibo::TAG_SIZE];
        amiibo::pack(&parsed, &plain, &mut dump);
        let dump_path = dir.join("tag.bin");
        std::fs::write(&dump_path, dump).expect("dump file");
        let keys_path = dir.join("keys.bin");
        if keys_as_hex {
            let mut text = String::new();
            for byte in keys {
                text.push_str(&format!("{byte:02x}"));
            }
            std::fs::write(&keys_path, text).expect("hex keys file");
        } else {
            std::fs::write(&keys_path, keys).expect("raw keys file");
        }
        (dir, dump_path)
    }

    fn c_path(path: &std::path::Path) -> std::ffi::CString {
        std::ffi::CString::new(path.to_str().unwrap()).unwrap()
    }

    /// the App's own amiibo dump + keys load live, and clearing removes the tag
    #[test]
    fn the_amiibo_dump_and_keys_load_and_clear() {
        let _guard = test_lock();
        reset();
        let (dir, dump) = synthetic_amiibo_files("load", false);
        let path = c_path(&dump);
        assert_eq!(zk_set_amiibo_path(path.as_ptr()), 0, "a valid synthetic tag loads: {}", last_error().unwrap_or_default());
        {
            let mut store = with_amiibo(|store| store.clone());
            let tag = store.as_mut().expect("a loaded tag");
            assert_eq!(tag.uid(), [1, 2, 3, 4, 5, 6, 7], "the uid comes from the dump");
            let plain = tag.plaintext().expect("the loaded tag verifies");
            assert_eq!(plain[amiibo::SETTINGS_AT], 0x30, "the settings flags are readable");
        }
        // a loaded system shares this store: the nfc service sees the tag live
        assert!(with_amiibo(|store| store.is_some()));
        assert_eq!(zk_clear_amiibo(), 0);
        assert!(with_amiibo(|store| store.is_none()), "cleared live");
        let _ = std::fs::remove_dir_all(&dir);
        reset();
    }

    /// the hex key file form works too
    #[test]
    fn hex_amiibo_keys_load() {
        let _guard = test_lock();
        reset();
        let (dir, dump) = synthetic_amiibo_files("hex", true);
        let path = c_path(&dump);
        assert_eq!(zk_set_amiibo_path(path.as_ptr()), 0, "hex keys load: {}", last_error().unwrap_or_default());
        assert!(with_amiibo(|store| store.is_some()));
        assert_eq!(zk_clear_amiibo(), 0);
        let _ = std::fs::remove_dir_all(&dir);
        reset();
    }

    /// Writes a synthetic decrypted 540-byte dump (amiitool -d / wumiibo layout:
    /// 520-byte internal plaintext plus the tag's config pages) with no keys.bin
    fn synthetic_decrypted_dump(name: &str) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!("zk-amiibo-dec-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("temp dir");
        let mut plain = [0u8; amiibo::INTERNAL_SIZE];
        plain[0x28] = 0xA5; // page 4 magic, set by the console when the tag was set up
        plain[0x29] = 0x00;
        plain[0x2A] = 0x01;
        for (i, byte) in plain[amiibo::UID_AT..amiibo::UID_AT + 8].iter_mut().enumerate() {
            *byte = (i as u8) + 1;
        }
        plain[amiibo::ID_BLOCK_AT..amiibo::ID_BLOCK_AT + 8].copy_from_slice(&[0x12, 0x34, 0x05, 0x06, 0x00, 0x07, 0x08, 0x02]);
        plain[amiibo::SETTINGS_AT] = 0x30;
        plain[amiibo::SETTINGS_AT + 0x8A..amiibo::SETTINGS_AT + 0x8E].copy_from_slice(&0x10110E00u32.to_be_bytes());
        for (i, byte) in plain[amiibo::APP_DATA_AT..amiibo::APP_DATA_AT + 0x10].iter_mut().enumerate() {
            *byte = 0xA0 + i as u8;
        }
        let mut file = [0u8; amiibo::TAG_SIZE];
        file[..amiibo::INTERNAL_SIZE].copy_from_slice(&plain);
        let dump = dir.join("tag.bin");
        std::fs::write(&dump, file).expect("decrypted dump file");
        // deliberately no keys.bin: the decrypted form needs none
        (dir, dump)
    }


    /// a decrypted dump (no keys.bin) loads with no Nintendo key at all, and a
    /// file that is neither plaintext nor has keys is refused with a clear error
    #[test]
    fn decrypted_amiibo_dumps_need_no_keys() {
        let _guard = test_lock();
        reset();
        let (dir, dump) = synthetic_decrypted_dump("load");
        let path = c_path(&dump);
        assert_eq!(zk_set_amiibo_path(path.as_ptr()), 0, "a decrypted dump loads without keys: {}", last_error().unwrap_or_default());
        {
            let mut store = with_amiibo(|store| store.clone());
            let tag = store.as_mut().expect("a loaded tag");
            assert_eq!(tag.uid(), [1, 2, 3, 4, 5, 6, 7], "the UID comes from the plaintext internal block");
            let plain = tag.plaintext().expect("a decrypted tag is plaintext already");
            assert_eq!(plain[amiibo::SETTINGS_AT], 0x30);
            assert_eq!(&plain[amiibo::APP_DATA_AT..amiibo::APP_DATA_AT + 4], &[0xA0, 0xA1, 0xA2, 0xA3]);
        }
        assert_eq!(zk_clear_amiibo(), 0);

        // neither plaintext nor keys: a clear refusal, no fake tag
        let garbage = dir.join("garbage.bin");
        let mut bytes = vec![0x5A; amiibo::TAG_SIZE];
        bytes[0x28] = 0x00;
        bytes[0x1E3] = 0x00;
        std::fs::write(&garbage, bytes).unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&garbage).as_ptr()), -1);
        let message = last_error().unwrap_or_default();
        assert!(message.contains("no amiibo keys") && message.contains("not a decrypted"), "unexpected: {message}");
        assert!(with_amiibo(|store| store.is_none()));
        let _ = std::fs::remove_dir_all(&dir);
        reset();
    }

    /// Writes a synthetic wumiibo identity-only bin (540 bytes: marker at 0x02,
    /// the identity block at 0x1DC, everything else zero), no keys.bin
    fn synthetic_wumiibo_dump(name: &str, identity: [u8; 8]) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!("zk-amiibo-wumiibo-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("temp dir");
        let mut file = [0u8; amiibo::TAG_SIZE];
        file[0x02] = 0x0F;
        file[0x03] = 0xE0;
        file[amiibo::ID_BLOCK_AT..amiibo::ID_BLOCK_AT + 8].copy_from_slice(&identity);
        let dump = dir.join("tag.bin");
        std::fs::write(&dump, file).expect("wumiibo dump file");
        (dir, dump)
    }

    /// a wumiibo identity-only bin loads with no keys: identity kept, random UID,
    /// zero appdata/settings; random files are still refused; with a keys.bin the
    /// encrypted path is tried first and rejects the identity-only dump
    #[test]
    fn wumiibo_identity_only_bins_load_without_keys() {
        let _guard = test_lock();
        reset();
        for (identity, name) in [
            ([0x21, 0x00, 0x00, 0x00, 0x00, 0x0B, 0x00, 0x02], "Marth"),
            ([0x01, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x02], "Link"),
            ([0x01, 0x00, 0x01, 0x00, 0x00, 0x16, 0x00, 0x02], "Toon Link"),
        ] {
            reset();
            let (dir, dump) = synthetic_wumiibo_dump(name, identity);
            let path = c_path(&dump);
            assert_eq!(zk_set_amiibo_path(path.as_ptr()), 0, "{name}: {} ", last_error().unwrap_or_default());
            {
                let mut store = with_amiibo(|store| store.clone());
                let tag = store.as_mut().expect("a loaded tag");
                assert!(tag.uid().iter().any(|&byte| byte != 0), "{name} gets a random UID");
                let plain = tag.plaintext().expect("a wumiibo tag is plaintext already");
                assert_eq!(&plain[amiibo::ID_BLOCK_AT..amiibo::ID_BLOCK_AT + 8], &identity, "{name} identity");
                assert_eq!(plain[amiibo::APP_DATA_AT], 0, "{name} appdata starts zero");
                assert_eq!(plain[amiibo::SETTINGS_AT], 0, "{name} settings start zero");
            }
            assert_eq!(zk_clear_amiibo(), 0);
            let _ = std::fs::remove_dir_all(dir);
        }

        // random bytes are not a decrypted dump
        let dir = std::env::temp_dir().join(format!("zk-amiibo-wumiibo-random-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let random = dir.join("random.bin");
        let mut bytes = [0u8; amiibo::TAG_SIZE];
        for (i, byte) in bytes.iter_mut().enumerate() {
            *byte = (i as u8).wrapping_mul(53).wrapping_add(7);
        }
        std::fs::write(&random, bytes).unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&random).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("no amiibo keys"), "unexpected: {}", last_error().unwrap_or_default());
        let _ = std::fs::remove_dir_all(dir);

        // a keys.bin next to the identity-only dump selects the encrypted path,
        // which refuses the (unsigned) dump: keys take priority
        let wumiibo = synthetic_wumiibo_dump("priority", [0x21, 0x00, 0x00, 0x00, 0x00, 0x0B, 0x00, 0x02]);
        let (encrypted_dir, _encrypted_dump) = synthetic_amiibo_files("priority-keys", false);
        std::fs::copy(encrypted_dir.join("keys.bin"), wumiibo.0.join("keys.bin")).expect("keys.bin next to the dump");
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&wumiibo.1).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("does not verify"), "unexpected: {}", last_error().unwrap_or_default());
        let _ = std::fs::remove_dir_all(wumiibo.0);
        let _ = std::fs::remove_dir_all(encrypted_dir);
        reset();
    }

    /// bad paths, dumps, keys and tags are refused and leave the previous tag
    #[test]
    fn amiibo_path_and_dump_errors_are_reported() {
        let _guard = test_lock();
        reset();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(std::ptr::null()), -1);
        assert!(last_error().unwrap_or_default().contains("path is NULL"));
        let (dir, dump) = synthetic_amiibo_files("errors", false);
        // a missing file
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&dir.join("missing.bin")).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("cannot read"));
        // a dump of the wrong size
        let short = dir.join("short.bin");
        std::fs::write(&short, [0u8; 100]).unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&short).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("not a 540-byte"));
        // keys missing next to a valid dump
        let orphan = dir.join("orphan");
        std::fs::create_dir_all(&orphan).unwrap();
        std::fs::copy(&dump, orphan.join("tag.bin")).unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&orphan.join("tag.bin")).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("no amiibo keys"));
        // malformed keys (wrong length hex)
        std::fs::write(orphan.join("keys.bin"), "0011\n").unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&orphan.join("tag.bin")).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("keys"));
        // a damaged dump (HMAC mismatch) with the right keys next to it
        let mut damaged = std::fs::read(&dump).unwrap();
        damaged[0x100] ^= 0x5A;
        let bad_dir = dir.join("bad");
        std::fs::create_dir_all(&bad_dir).unwrap();
        std::fs::write(bad_dir.join("tag.bin"), &damaged).unwrap();
        std::fs::copy(dir.join("keys.bin"), bad_dir.join("keys.bin")).unwrap();
        crate::clear_last_error();
        assert_eq!(zk_set_amiibo_path(c_path(&bad_dir.join("tag.bin")).as_ptr()), -1);
        assert!(last_error().unwrap_or_default().contains("does not verify"));
        assert!(with_amiibo(|store| store.is_none()), "nothing loaded on failures");
        let _ = std::fs::remove_dir_all(&dir);
        reset();
    }
}
