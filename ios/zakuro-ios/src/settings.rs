//! The console settings the app Settings pages set: region, country, language,
//! clock, birthday, texture sampling, right-eye rendering and the camera picture.
//!
//! Each setting is stored here (process-wide, like the renderer switches) and
//! folded into the Config of the next zk_create or zk_create_presented; a system
//! already loaded keeps what it started with. The camera frame is handed to the
//! next load as its camera picture. The FFI contract and the value tables are in
//! ios/zakuro-ios/docs/system-settings.md and ios/ZakuroBridge.h.
//!
//! The defaults are the console own and change nothing an app does not set:
//! region from the title product code, country from that region, language
//! English, the device clock, birthday 1/1, texture sampling as the game asks,
//! the right eye as the title draws it and no camera (black frames).
//!
//! None of this touches the AOT path: the settings only pick values the guest
//! reads (cfg blocks, the shared page) or the renderer samples with, and the
//! camera is a picture the app gave; no interpreter or JIT path is involved.

use std::sync::{Arc, Mutex};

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
    /// the pictures the app gave, by the console's camera index: 0 outer right,
    /// 1 inner, 2 outer left
    cameras: [Option<Arc<Picture>>; 3],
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
            cameras: [None, None, None],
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

/// The camera's pictures the app gave, as the camera source of a load.
pub(crate) struct Cameras {
    pictures: [Option<Arc<Picture>>; 3],
}

impl Camera for Cameras {
    fn capturing(&mut self, _on: bool) {}

    /// the inner camera's picture, the one a frontend with a single picture shows
    fn picture(&mut self) -> Option<Arc<Picture>> {
        self.pictures[CAMERA_ORDER[0]].clone()
    }

    fn picture_for(&mut self, camera: usize) -> Option<Arc<Picture>> {
        self.pictures.get(camera).and_then(|picture| picture.clone())
    }
}

/// The per-camera pictures a load should see, none when the app set none (the
/// "no camera" source, black frames).
pub(crate) fn cameras() -> Option<Cameras> {
    let pictures = with_pending(|pending| pending.cameras.clone());
    pictures.iter().any(Option::is_some).then_some(Cameras { pictures })
}

/// One line naming the cameras the app set pictures for, for the load log.
pub(crate) fn camera_summary() -> String {
    let pictures = with_pending(|pending| pending.cameras.clone());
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
    if !pending.cameras.iter().all(Option::is_none) {
        parts.push(format!("camera pictures: {cameras}"));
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

/// Sets one camera's picture for the next load: camera 0 is the inner camera,
/// 1 the outer left, 2 the outer right (the console's camera order is outer
/// right, inner, outer left; the docs map it). RGBA8 pixels, width by height,
/// copied here so the app buffer only has to live for this call. The picture is
/// fitted to the frame the title asks for (centre cropped) and stays that
/// camera's picture until replaced or cleared; a camera the app sets none for
/// gives black frames. Passing NULL clears just that camera. Returns 0, or -1
/// for a camera index outside 0..=2, a zero-sized frame, a side over 4096 or
/// over 32 MiB RGBA, with the reason in zk_last_error.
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
    with_pending(|pending| pending.cameras[slot] = Some(Arc::new(picture)));
    eprintln!(
        "zk_set_camera_frame: the next load's {} camera shows a {width}x{height} picture",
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
        with_pending(|pending| pending.cameras = [None, None, None]);
        eprintln!("zk_clear_camera_frame: the next load's camera source is none (black frames)");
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
    with_pending(|pending| pending.cameras[slot] = None);
    eprintln!(
        "zk_clear_camera_frame: the next load's {} camera gives black frames",
        CAMERA_NAMES[usize::try_from(camera).unwrap_or(0)]
    );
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
    /// left, so the per-camera pictures land on the slots the cam service asks
    /// for and a frontend's picture() is the inner one.
    #[test]
    fn the_camera_frames_map_to_the_console_cameras() {
        let _guard = test_lock();
        reset();
        assert!(cameras().is_none(), "no camera by default");
        // 2x2 red inner, 2x2 green outer right: RGBA in, RGB stored
        let red = [255, 0, 0, 255].repeat(4);
        let green = [0, 255, 0, 255].repeat(4);
        assert_eq!(zk_set_camera_frame(0, red.as_ptr(), 2, 2), 0, "inner");
        assert_eq!(zk_set_camera_frame(2, green.as_ptr(), 2, 2), 0, "outer right");
        let mut frontend = cameras().expect("two pictures set");
        // console order: 0 outer right (the app's camera 2), 1 inner (camera 0), 2 outer left (unset)
        assert_eq!(frontend.picture_for(0).map(|picture| picture.rgb[0]), Some(0), "outer right is green");
        assert_eq!(frontend.picture_for(1).map(|picture| picture.rgb[0]), Some(255), "inner is red");
        assert!(frontend.picture_for(2).is_none(), "outer left was not set");
        assert_eq!(frontend.picture().map(|picture| picture.rgb[0]), Some(255), "picture() is the inner camera");
        // replaced by the next one on the same camera; the others stay
        let blue = [10u8, 20, 30, 255];
        assert_eq!(zk_set_camera_frame(2, blue.as_ptr(), 1, 1), 0);
        let mut frontend = cameras().expect("still set");
        assert_eq!(frontend.picture_for(0).map(|picture| (picture.width, picture.rgb.clone())), Some((1, vec![10, 20, 30])));
        assert_eq!(frontend.picture_for(1).map(|picture| picture.width), Some(2), "inner unchanged");
        assert_eq!(frontend.picture_for(0).map(|picture| picture.fit), Some(camera::Fit::Fill));
        reset();
    }

    /// three cameras set independently: one can be cleared alone, -1 clears all,
    /// and a NULL frame clears just its camera
    #[test]
    fn one_camera_can_be_cleared_alone() {
        let _guard = test_lock();
        reset();
        let frame = [1u8, 2, 3, 255];
        for camera in 0..=2 {
            assert_eq!(zk_set_camera_frame(camera, frame.as_ptr(), 1, 1), 0, "camera {camera}");
        }
        let mut frontend = cameras().expect("all three");
        for camera in 0..3 {
            assert!(frontend.picture_for(camera).is_some(), "camera {camera}");
        }
        // clear the app's camera 0 (inner, console 1) alone
        assert_eq!(zk_clear_camera_frame(0), 0);
        let mut frontend = cameras().expect("outer cameras still set");
        assert!(frontend.picture_for(1).is_none(), "inner cleared");
        assert!(frontend.picture_for(0).is_some(), "outer right stays");
        assert!(frontend.picture_for(2).is_some(), "outer left stays");
        assert!(frontend.picture().is_none(), "picture() was the inner camera");
        // NULL on one camera clears just that one
        assert_eq!(zk_set_camera_frame(0, frame.as_ptr(), 1, 1), 0);
        assert_eq!(zk_set_camera_frame(1, std::ptr::null(), 0, 0), 0);
        let mut frontend = cameras().expect("inner and outer right");
        assert!(frontend.picture_for(2).is_none(), "outer left cleared by NULL");
        assert!(frontend.picture_for(1).is_some(), "inner back");
        // -1 clears all
        assert_eq!(zk_clear_camera_frame(-1), 0);
        assert!(cameras().is_none(), "no camera source left");
        reset();
    }

    /// bad camera indexes and frame sizes are refused and leave the set pictures
    /// alone; blank frames come from the cameras the app set none for
    #[test]
    fn camera_arguments_are_checked() {
        let _guard = test_lock();
        reset();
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
        assert!(cameras().is_none(), "a refused picture is not installed");
        // the order one value is: the picture the app set
        assert_eq!(zk_set_camera_frame(1, single.as_ptr(), 1, 1), 0);
        assert_eq!(cameras().expect("one camera").picture_for(2).map(|picture| picture.width), Some(1), "app camera 1 is outer left, console 2");
        reset();
    }
}
