//! C ABI for embedding Zakuro's 3DS runtime in an iOS app.
//!
//! This crate is copied into a Zakuro checkout as `crates/zakuro-ios` and
//! built with `cargo build -p zakuro-ios --target aarch64-apple-ios`.
//!
//! The Rust side owns `System`; Swift only sees opaque pointers. All calls
//! must happen on the same serial queue.
//!
//! ## Error reporting
//!
//! `zk_create`, the saved-state calls in [`savestate`], the hardware and
//! presenter calls and [`zk_set_dlc_paths`] record a human-readable,
//! thread-local message on failure;
//! [`zk_last_error`] returns it. A successful `zk_create`, state measurement,
//! state copy or state load clears the message. Calls that only read
//! diagnostics never touch it.
//!
//! ## Linked game code
//!
//! A build with `--features linked` carries one title's 3dsrecomp-generated
//! tables, which the app links in as a static archive beside this library, and
//! [`zk_create`] hands them to Zakuro so the game runs as AOT C instead of in
//! the interpreter. The default build is the interpreter-only shell and links
//! nothing extra. The repository's `scripts/README.md` has the build and
//! version-matching rules; [`zk_linked_code`], [`zk_linked_program_id`] and
//! [`zk_recompiled`] report what a build and a loaded system ended up using,
//! and [`zk_recompiled_status`] explains a fallback.
//!
//! The interpreter-only shell can also take one game's AOT code at run time:
//! the AOT-first build ships a per-game GamePack dylib in the app bundle, the
//! shell dlopen()s it and the pack registers its tables with
//! [`gamepack::zk_register_gamepack`], which [`zk_create`] then runs through
//! the same `Config.linked` path. GamePack C ABI v1 is declared in
//! `ios/zakuro-ios/include/zakuro_gamepack.h`; the statically linked
//! single-game flow above is unchanged and keeps precedence when present.
//!
//! ## Performance diagnostics
//!
//! [`zk_last_frame_micros`], [`zk_last_frame_gpu_busy_micros`],
//! [`zk_last_screen_read_micros`] and [`zk_last_audio_take_micros`] time the
//! frame loop's FFI calls, and every
//! [`perf::DEFAULT_LOG_INTERVAL`] frames the library prints a `zk_perf` line to
//! stderr (visible in `idevicesyslog` without any Swift change) that splits
//! frame time into emulated CPU, software GPU, screen read and audio. The
//! optional `profiling` feature adds guest-PC hot spots to that line, and
//! [`zk_profiler_start`] / [`zk_profiler_hot_spots`] let the app ask directly.
//! `ios/zakuro-ios/README.md` has the measurement method and how to read the numbers.
//!
//! ## Hardware rendering
//!
//! The 3D is drawn by Zakuro's software PICA200 unless the app asks for the
//! host GPU, which on iOS is Metal through MoltenVK: [`zk_set_hardware_renderer`]
//! turns it on for the systems [`zk_create`] makes afterwards, and a library
//! built with `ZAKURO_IOS_HARDWARE=1` has it on by default (the spike switch,
//! so a device test needs no Swift change). A system whose Vulkan device fails
//! to start falls back to software by itself and logs why.
//!
//! [`zk_hardware_probe`] says whether a Vulkan device can be made at all,
//! [`zk_hardware_status`] says what a loaded system ended up drawing on,
//! [`zk_set_vulkan_library`] names the MoltenVK library when the app keeps it
//! somewhere the lookup does not expect, and [`zk_set_hardware_option`] sets the
//! renderer's tuning switches (GPU versus CPU vertex shading) before a load.
//! `METAL.md` has the architecture, the MoltenVK findings and the spike plan.
//!
//! The GPU's own execution time is a diagnostic of its own: with
//! `ZAKURO_GPU_TIMES=1` set before a load, the renderer writes timestamps and
//! keeps per-kind totals, and `zk_gpu_exec_micros_per_frame` /
//! `zk_gpu_times_line` report them for the diagnostics export. The periodic
//! `zk_perf` line carries the average and a second `zk_gpu:` line has the
//! breakdown. It costs timestamp writes and fences, so a normal build leaves it
//! off; the app's diagnostic profiles turn it on.
//!
//! The internal resolution the host-GPU renderer draws the 3D at is a separate,
//! process-wide switch: [`zk_set_render_scale`] picks 1x (the console's own
//! 400×240, the default) to 10x, and the value is read when a system loads, like
//! the renderer switch. The software PICA200 always draws at 1x.
//!
//! ## Presentation on a CAMetalLayer
//!
//! The A0 path above still copies every screen out of the GPU memory and shows
//! it as a `CGImage`. The optional A1 path in [`presenter`] instead presents the
//! screens on a `CAMetalLayer` the app owns: [`presenter::zk_presenter_create`]
//! makes a Vulkan surface and swapchain from the app's `UIView`,
//! [`presenter::zk_create_presented`] loads a system on the device the renderer
//! shares with it, and [`presenter::zk_present`] shows each frame without a
//! readback. A device without MoltenVK, or one where the renderer cannot start,
//! keeps working: the app falls back to `zk_create` + `zk_read_screen`, and a
//! presented system whose renderer stayed on the CPU presents its pixels through
//! the same Metal layer. The existing `zk_*` signatures are unchanged.
//!
//! ## Saved states
//!
//! [`savestate`] exposes Zakuro's instant save/load pair to the app: the whole
//! console (CPU, kernel, services, GPU state and the four memories) is written
//! to one compressed blob between frames and put back later, with
//! [`savestate::zk_save_state_size`] / [`savestate::zk_save_state_copy`] /
//! [`savestate::zk_load_state`]. The container is checked before Zakuro reads
//! it, so a truncated or damaged file cannot ask the allocator for gigabytes or
//! touch the running console. Measured states are kept until copied/discarded
//! and released with the handle.
//!
//! ## Cheat codes
//!
//! [`cheats`] is the app-facing side of Zakuro's cheat engine: a title's
//! Action Replay / Gateway codes live in a text file the app owns (the
//! Citra/Azahar `[name]` + `*citra_enabled` + `XXXXXXXX YYYYYYYY` format), and
//! [`cheats::zk_cheats_load`] / [`cheats::zk_cheats_save`] /
//! [`cheats::zk_cheats_json`] / [`cheats::zk_cheats_set_enabled`] load, write,
//! list and switch them on and off. The runtime's frame loop runs the enabled
//! ones once per frame by itself (upstream `System::run_frame` calls the core's
//! `cheats::run` before the CPU steps), so nothing here needs a tick call and a
//! switch applies from the next frame. The path is an argument, never the data
//! directory, and the build carries no bundled code database (see
//! `patches/0011-remove-enhancements-data.patch`).
//!
//! ## Downloadable content (DLC)
//!
//! A title's DLC are data packs it opens by content index; they come as
//! decrypted CIAs and the launcher pushes them beside the game's data. The app
//! discovers them (its own folder layout) and hands their paths to
//! [`zk_set_dlc_paths`] before [`zk_create`] / [`presenter::zk_create_presented`];
//! the load checks every file before the loader reads it: a decrypted DLC CIA
//! whose title id **low half** matches the base game's (the loader's own
//! `same_game` rule), holding readable RomFS contents. Encrypted files, a base
//! game or update CIA (those carry executable code), DLC of another game and
//! incomplete files are refused and logged, never attached: the base game still
//! runs, [`zk_dlc_status`] says what attached and why the rest did not, and the
//! AOT-only path is unchanged because DLC bytes are only read through their
//! RomFS and never executed. `ios/zakuro-ios/docs/dlc.md` has the data contract
//! and the app-facing signature.
//!
//! ## Console settings
//!
//! The app's Settings pages can set what the console reports and how the 3D is
//! drawn for the next load: [`zk_set_region`] (with
//! [`zk_set_country`] and [`zk_set_language`]), [`zk_set_clock`],
//! [`zk_set_birthday`], [`zk_set_texture_sampling`] (the game's own filtering,
//! nearest or linear), [`zk_set_disable_right_eye`] (force 3D off and keep the
//! right eye out of the picture), [`zk_set_new3ds`] (the console model a load
//! reports), [`zk_set_username`] / [`zk_set_mac`] / [`zk_console_id`] and
//! [`zk_set_play_coins`] / [`zk_set_steps_per_hour`] for the console's profile
//! (owner name, MAC, device id, play coins and pedometer),
//! [`zk_set_camera_frame`] / [`zk_clear_camera_frame`] for the camera
//! pictures the titles see, one picture (or black frames) per console camera
//! (inner, outer left, outer right), and [`zk_set_amiibo_path`] /
//! [`zk_clear_amiibo`] for the user's own amiibo tag (dump + keys, live). All of them are process-wide and
//! apply to the next [`zk_create`] / [`presenter::zk_create_presented`]; an
//! already loaded system keeps its console values, except the camera pictures,
//! which are live: a frame sent while a title runs shows up on its next camera
//! capture, no reload needed, and stays until it is replaced or cleared. The
//! values, ranges and the exact behaviour are in
//! `ios/zakuro-ios/docs/system-settings.md` and `ios/ZakuroBridge.h`; they only
//! pick values the guest reads or the renderer samples with, so the AOT-only
//! path is unchanged.
//!
//! Zakuro's own `log` records (the loader's linked-code warnings, GPU warnings)
//! are forwarded to stderr by [`zk_create`], because an iOS app installs no
//! logger and they would otherwise be dropped.

use std::cell::{Cell, RefCell};
use std::ffi::{c_char, c_void, CStr, CString};
use std::path::PathBuf;
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU8, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use zakuro_common::Screen;
use zakuro_core::loader;
use zakuro_core::services::hid::{InputState, PadState};
use zakuro_core::{Config, FrameOutcome, System};
use zakuro_gpu::SharedDevice;

mod cheats;
mod dlc;
mod gamepack;
mod perf;
mod presenter;
mod room;
mod savestate;
mod settings;

thread_local! {
    /// Last failure recorded on the current thread; empty when there is none.
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::default());
    /// New 3DS C-stick vector for the next `zk_set_input` on this thread. It is
    /// kept apart because `zk_set_input` predates the C-stick and keeps its
    /// signature (existing apps call it without one); `zk_set_cstick` stores
    /// the vector here and `zk_set_input` copies it into the pushed state.
    static C_STICK: Cell<(f32, f32)> = Cell::new((0.0, 0.0));
    /// Last text [`zk_recompiled_status`] or [`zk_profiler_hot_spots`] returned
    /// on the current thread. Kept apart from `LAST_ERROR` so those calls never
    /// disturb the error contract.
    static LAST_STATUS: RefCell<CString> = RefCell::new(CString::default());
    /// Last JSON document [`zk_keyboard_request_json`] returned on the current
    /// thread. Kept apart from `LAST_STATUS` and `LAST_ERROR` so polling the
    /// software keyboard never disturbs the status or error contracts.
    static KEYBOARD_JSON: RefCell<CString> = RefCell::new(CString::default());
}

/// Why a C string argument could not be converted to a path.
enum CPathError {
    /// The pointer was `NULL`.
    Null,
    /// The bytes were not valid UTF-8, so they cannot be turned into a `PathBuf`
    /// that round-trips on every platform.
    NotUtf8,
}

/// Converts a NUL-terminated C path into a `PathBuf`.
fn cpath(p: *const c_char) -> Result<PathBuf, CPathError> {
    if p.is_null() {
        return Err(CPathError::Null);
    }
    // SAFETY: the FFI contract requires a non-NULL `rom` / `data_dir` argument to
    // be a NUL-terminated string that stays valid for the duration of this call.
    // `CStr::from_ptr` reads only up to the first NUL and does not retain `p`.
    let bytes = unsafe { CStr::from_ptr(p) };
    bytes
        .to_str()
        .map(PathBuf::from)
        .map_err(|_| CPathError::NotUtf8)
}

/// Reads a NUL-terminated C string as UTF-8, or `None` for a NULL pointer or
/// bytes that are not valid UTF-8.
fn read_c_string(pointer: *const c_char) -> Option<String> {
    if pointer.is_null() {
        return None;
    }
    // SAFETY: the FFI contract requires a non-NULL argument to be a
    // NUL-terminated string that stays valid for the duration of this call; it
    // is copied out and not retained.
    unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .ok()
        .map(str::to_owned)
}

/// Records `message` as the calling thread's last error.
pub(crate) fn set_last_error(message: impl Into<String>) {
    // Escape interior NULs first so `CString::new` cannot fail: the FFI path must
    // not panic. `unwrap_or_default` is then only a belt-and-braces fallback.
    let message: String = message.into();
    let message = message.replace('\0', "\\0");
    let message = CString::new(message).unwrap_or_default();
    // `try_with`: the TLS slot may already be destroyed during thread teardown.
    let _ = LAST_ERROR.try_with(|slot| *slot.borrow_mut() = message);
}

/// Marks the calling thread as having no pending error.
fn clear_last_error() {
    let _ = LAST_ERROR.try_with(|slot| *slot.borrow_mut() = CString::default());
}

/// One title's code, recompiled by 3dsrecomp at build time and linked into the
/// app instead of loaded from a library at run time. See `scripts/README.md`.
#[cfg(feature = "linked")]
mod linked {
    use std::ffi::c_void;
    use std::ptr;

    use zakuro_core::recompiled::Linked;

    // The tables 3dsrecomp's generated C exports: the executable's entry
    // points, its CRO modules, and what the code was made from (`recomp.h`,
    // "Exported symbols"; there is no title ID among them).
    //
    // The generated archive the app links defines these; a `linked` build
    // without it fails at the app's final link with undefined `recomp_*`
    // symbols, which is intended.
    #[cfg(not(test))]
    extern "C" {
        static recomp_abi: u32;
        static recomp_generation: u32;
        static recomp_entry_count: u32;
        static recomp_entries: u8;
        static recomp_module_count: u32;
        static recomp_modules: u8;
        static recomp_origins: u8;
    }

    /// The 3DS title ID of the game the linked tables came from, baked at build
    /// time by `build.rs` from `ZAKURO_LINKED_PROGRAM_ID`.
    ///
    /// `Linked::new` needs it so the loader can check that the code matches the
    /// title in the ROM; a `3dsrecomp port` program bakes it into its `main.rs`
    /// the same way, because the symbols carry the tables but not the title.
    pub fn program_id() -> Option<u64> {
        let value = option_env!("ZAKURO_LINKED_PROGRAM_ID")?;
        let digits = value.trim();
        let digits = digits
            .strip_prefix("0x")
            .or_else(|| digits.strip_prefix("0X"))
            .unwrap_or(digits);
        u64::from_str_radix(digits, 16).ok()
    }

    /// The linked tables as Zakuro's `Linked`, or `None` when the build has no
    /// title ID to go with them.
    pub fn code() -> Option<Linked> {
        let program_id = program_id()?;
        // SAFETY: `tables` reads the constant tables of the code 3dsrecomp
        // generated, which the app links in and which live for the whole
        // process; `recomp.h` declares their layout and `recomp-abi` keeps the
        // Rust `Linked` in step with it.
        let (abi, entries, entry_count, modules, module_count, generation, origins) =
            unsafe { tables() };
        // SAFETY: the arguments are exactly those tables: the interface
        // version, the arrays and their counts, and the generation and origins
        // of the same generated code, as `Linked::new` and `with_origins` ask.
        Some(unsafe {
            Linked::new(program_id, abi, entries, entry_count, modules, module_count)
                .with_origins(generation, origins)
        })
    }

    /// A one-line description of the linked tables for the `zk_create` log: the
    /// build-time title, interface version, generation and table sizes.
    ///
    /// Reading the tables is safe here for the same reason as in [`code`], and
    /// `None` means the build has no title ID to go with them.
    pub fn describe_tables() -> Option<String> {
        let program_id = program_id()?;
        // SAFETY: as in `code`; `tables` lives for the whole process.
        let (abi, _, entry_count, _, module_count, generation, _) = unsafe { tables() };
        Some(format!(
            "tables for title {program_id:016X}: interface ABI {abi}, generation {generation}, \
             {entry_count} entry points, {module_count} modules"
        ))
    }

    /// The tables' addresses and counts, as `recomp.h` declares them.
    ///
    /// # Safety
    ///
    /// reads the `recomp_*` tables, which only the generated archive the app
    /// links defines.
    #[cfg(not(test))]
    unsafe fn tables() -> (
        u32,
        *const c_void,
        u32,
        *const c_void,
        u32,
        u32,
        *const c_void,
    ) {
        (
            recomp_abi,
            ptr::addr_of!(recomp_entries) as *const c_void,
            recomp_entry_count,
            ptr::addr_of!(recomp_modules) as *const c_void,
            recomp_module_count,
            recomp_generation,
            ptr::addr_of!(recomp_origins) as *const c_void,
        )
    }

    /// Stand-ins shaped like the tables `recomp.h` declares but holding no code,
    /// so host unit tests can build a `Linked` without a ROM or a generated
    /// archive.
    ///
    /// The interface version is `recomp.h`'s `RECOMP_ABI`, which upstream raises
    /// when the layout or meaning of the tables changes.
    ///
    /// # Safety
    ///
    /// always safe; `unsafe` to match the real `tables`.
    #[cfg(test)]
    unsafe fn tables() -> (
        u32,
        *const c_void,
        u32,
        *const c_void,
        u32,
        u32,
        *const c_void,
    ) {
        // aligned for `Entry`/`Module`/`Origins`, only ever used as addresses
        static EMPTY: u64 = 0;
        let empty = ptr::addr_of!(EMPTY) as *const c_void;
        (5, empty, 0, empty, 0, 5, empty)
    }
}

/// Why the code linked into this build could not be run, recorded by
/// [`zk_create`] for [`zk_recompiled_status`].
///
/// The loader reports the same thing through `log::warn!` (forwarded to stderr
/// by [`perf::install_logger`]), but the app's status line should not have to
/// grep the log. The interface-version check is repeated in [`zk_create`] before
/// loading so the reason is known even when the loader's log is not kept.
static LINKED_REFUSAL: Mutex<Option<String>> = Mutex::new(None);

/// Records why the AOT code handed to the loader cannot be run.
///
/// A statically `linked` build discovers such a reason from its build-time
/// tables and the interpreter-only shell from a GamePack registered at run time
/// ([gamepack::zk_register_gamepack]); the status path reads it back through
/// [`linked_refusal`].
fn set_linked_refusal(reason: impl Into<String>) {
    *LINKED_REFUSAL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(reason.into());
}

/// The reasons most recently recorded by [`zk_create`], if any.
fn linked_refusal() -> Option<String> {
    LINKED_REFUSAL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

/// Forgets a refusal so a new `zk_create` does not report the old one.
fn clear_linked_refusal() {
    *LINKED_REFUSAL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
}

/// Hardware rendering: whether the systems [`zk_create`] makes draw the 3D on
/// the host GPU (Vulkan; MoltenVK over Metal on iOS) instead of in software.
///
/// The switch is process-wide and applies to the next [`zk_create`] call, not
/// to systems already loaded. `ZAKURO_IOS_HARDWARE` at build time makes it the
/// default, so the device spike can be a plain `cargo build` (see `METAL.md`).
const HARDWARE_AUTO: u8 = 0;
const HARDWARE_ON: u8 = 1;
const HARDWARE_OFF: u8 = 2;

/// What [`zk_set_hardware_renderer`] last asked for.
static HARDWARE_SETTING: AtomicU8 = AtomicU8::new(HARDWARE_AUTO);

/// What the last [`zk_hardware_probe`] found, for [`zk_hardware_status`] with a
/// `NULL` handle (there is no `System` to ask then).
static HARDWARE_PROBE: Mutex<Option<String>> = Mutex::new(None);

/// Whether [`zk_create`] should pass `Config.hardware_renderer = true`: the
/// run-time setting when one was made, else whether the library was built with
/// `ZAKURO_IOS_HARDWARE` set.
fn hardware_requested() -> bool {
    match HARDWARE_SETTING.load(Ordering::Relaxed) {
        HARDWARE_ON => true,
        HARDWARE_OFF => false,
        _ => matches!(
            option_env!("ZAKURO_IOS_HARDWARE").map(str::trim),
            Some("1" | "on" | "true" | "yes")
        ),
    }
}

/// Internal render resolution: the scale [`zk_create`] and
/// [`presenter::zk_create_presented`] hand the loader as `Config.resolution`,
/// where `1` is the 3DS's own 400×240 and `10` is 4000×2400.
///
/// The loader builds the renderer once, while it loads a system, so a new scale
/// applies to the next load and never rebuilds a loaded system's renderer.
const DEFAULT_RENDER_SCALE: u32 = 1;
/// Smallest accepted internal scale: the console's own pixels.
const MIN_RENDER_SCALE: u32 = 1;
/// Largest accepted internal scale: 10x (4000×2400), 100 times the pixels of 1x.
/// Very high scales cost GPU time and memory; the app labels them as such.
const MAX_RENDER_SCALE: u32 = 10;

/// The process-wide internal render scale; see [`zk_set_render_scale`].
static RENDER_SCALE: AtomicU32 = AtomicU32::new(DEFAULT_RENDER_SCALE);

/// The render scale a load should use, clamped into the accepted range in case
/// the atomic ever holds anything else.
fn render_scale() -> u32 {
    RENDER_SCALE
        .load(Ordering::Relaxed)
        .clamp(MIN_RENDER_SCALE, MAX_RENDER_SCALE)
}

/// The optional decrypted update CIA an app may load beside the base game.
///
/// zk_set_update_path stores it for the next zk_create/zk_create_presented;
/// the loader attaches the update's code and exheader to the base title, and
/// the AOT GamePack must have been built from that update's content 0.
static UPDATE_PATH: Mutex<Option<PathBuf>> = Mutex::new(None);

/// The update path the next load should pass to Zakuro, if any.
fn update_path() -> Option<PathBuf> {
    UPDATE_PATH.lock().ok().and_then(|path| path.clone())
}

/// Texture packs are on by default, like upstream's Config.texture_packs.
///
/// zk_set_texture_packs flips this for the systems the next zk_create or
/// zk_create_presented loads. The loader reads a pack only when
/// data_dir/mods/<title id>/textures exists, so leaving this on w/ no pack in
/// place changes nothing.
static TEXTURE_PACKS: AtomicBool = AtomicBool::new(true);

/// Whether the next load should swap the title's textures for its texture pack.
fn texture_packs_enabled() -> bool {
    TEXTURE_PACKS.load(Ordering::Relaxed)
}

/// Stores a new render scale, or leaves the old one and returns `false` for a
/// value outside `1..=10`.
fn store_render_scale(scale: u32) -> bool {
    if !(MIN_RENDER_SCALE..=MAX_RENDER_SCALE).contains(&scale) {
        return false;
    }
    RENDER_SCALE.store(scale, Ordering::Relaxed);
    true
}

/// Stores `text` as the last [`zk_hardware_probe`] result.
fn set_hardware_probe(text: impl Into<String>) {
    *HARDWARE_PROBE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(text.into());
}

/// The last [`zk_hardware_probe`] result, if it ran.
fn hardware_probe_result() -> Option<String> {
    HARDWARE_PROBE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

/// Logs what a freshly loaded system ended up drawing the 3D on.
///
/// [`zk_create`] prints this once per load, next to the linked-code lines, so
/// `idevicesyslog` answers "did the spike take the GPU path?" without an app
/// change. `METAL.md` explains the build and device steps.
/// Logs where a loaded title's texture pack would be, so a device log says
/// whether one is in place. The loader's own texture pack line lists what it
/// read, and zk_set_texture_packs says whether packs are on at all.
fn log_texture_pack_outcome(system: &System) {
    if !texture_packs_enabled() {
        return;
    }
    let Some(data_dir) = system.config.data_dir.as_deref() else {
        eprintln!("zk_create: texture packs on, but no data directory was given; none can be read");
        return;
    };
    let Some(title) = system.title.as_ref() else {
        eprintln!("zk_create: texture packs on, but the title did not load");
        return;
    };
    let dir = zakuro_core::mods::textures(data_dir, title.program_id());
    if dir.is_dir() {
        eprintln!(
            "zk_create: texture pack folder {} exists; the loader's texture pack line lists what it read",
            dir.display()
        );
    } else {
        eprintln!(
            "zk_create: texture packs on, no pack folder at {} (the game's own textures are used)",
            dir.display()
        );
    }
}

fn log_hardware_outcome(system: &System) {
    let requested = system.config.hardware_renderer;
    if system.gpu.draws_on_gpu() {
        let presentation = if system.gpu.shows_directly() {
            "the screens go straight to the CAMetalLayer (no readback)"
        } else {
            "screens are read back for presentation"
        };
        eprintln!(
            "zk_create: the 3D draws on the host GPU through Vulkan (MoltenVK over Metal on \
             iOS) at {}x; {presentation}",
            system.gpu.scale()
        );
    } else if requested {
        let presentation = if system.config.device.is_some() {
            "; the screens are uploaded through the CAMetalLayer"
        } else {
            ""
        };
        eprintln!(
            "zk_create: hardware rendering was requested but no Vulkan device started; the 3D \
             draws in software (the zk[WARN] line above has the reason){presentation}"
        );
    } else {
        eprintln!(
            "zk_create: the 3D draws in software (PICA200 on the CPU); hardware rendering is off \
             (see zk_set_hardware_renderer, METAL.md)"
        );
    }
}

/// Logs how a presented system will reach the app's `CAMetalLayer`: straight
/// from the renderer's GPU images, or uploaded from the CPU when the renderer
/// stayed in software. A plain `zk_create` says nothing here; its display path
/// is unchanged (readback + `CGImage`).
fn log_presentation_outcome(system: &System, presented: bool) {
    if !presented {
        return;
    }
    let presentation = if system.gpu.shows_directly() {
        "the screens go straight to the CAMetalLayer (no readback)"
    } else if system.gpu.draws_on_gpu() {
        "the renderer draws on the GPU but the screens are read back and uploaded through the \
         CAMetalLayer"
    } else {
        "the renderer is software; its pixels are uploaded through the CAMetalLayer"
    };
    eprintln!("zk_create_presented: {presentation}");
}

/// The text [`zk_hardware_status`] returns: what this system, or the last
/// probe, says about drawing on the host GPU.
fn hardware_status_text(system: *mut c_void) -> String {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`; only
    // read here, on the caller's serial queue.
    let Some(system) = (unsafe { (system as *mut System).as_ref() }) else {
        return match hardware_probe_result() {
            Some(result) => format!("no system: the last zk_hardware_probe reported {result}"),
            None => "no system: zk_hardware_status needs a handle returned by zk_create, or a \
                 zk_hardware_probe first"
                .to_owned(),
        };
    };
    let scale = system.gpu.scale();
    if system.gpu.draws_on_gpu() {
        let presentation = if system.gpu.shows_directly() {
            "the screens go straight to the CAMetalLayer (no readback)"
        } else {
            "screens are read back for presentation"
        };
        format!(
            "the 3D draws on the host GPU through Vulkan (MoltenVK over Metal on iOS) at {scale}x; \
             {presentation}"
        )
    } else if system.config.hardware_renderer {
        if system.config.device.is_some() {
            "the 3D draws in software; the screens are uploaded through the CAMetalLayer (the \
             zk[WARN] line in the log has the reason)"
                .to_owned()
        } else {
            "hardware rendering was requested but no Vulkan device started; the 3D draws in \
             software (the zk[WARN] line in the log has the reason)"
                .to_owned()
        }
    } else {
        "the 3D draws in software (PICA200 on the CPU); hardware rendering is off".to_owned()
    }
}

/// Stores `text` as the calling thread's last status text and returns a pointer
/// to it, owned by this library exactly like [`zk_last_error`]'s pointer.
fn set_status_text(text: impl Into<String>) -> *const c_char {
    let text: String = text.into();
    // Escape interior NULs so `CString::new` cannot fail: no panic across FFI.
    let text = text.replace('\0', "\\0");
    let text = CString::new(text).unwrap_or_default();
    match LAST_STATUS.try_with(|slot| {
        let mut slot = slot.borrow_mut();
        *slot = text;
        slot.as_ptr()
    }) {
        Ok(pointer) => pointer,
        // TLS is gone during teardown; report an empty string instead of panicking.
        Err(_) => ptr::null(),
    }
}

// -- Software keyboard (3DS library applet) JSON ------------------------------

/// The largest JSON document [`zk_keyboard_request_json`] returns, in bytes and
/// not counting the terminating NUL. Mirrors `ZK_KEYBOARD_JSON_MAX_BYTES` in
/// ios/ZakuroBridge.h; keep both in step. The hint and the button labels are
/// short by construction (the applet's configuration gives them fixed sizes), so
/// this caps a title's initial text, which the configuration does not bound.
pub(crate) const KEYBOARD_JSON_MAX_BYTES: usize = 16 * 1024;

/// How many JSON bytes of the initial text [`zk_keyboard_request_json`] may
/// spend, after escaping. A longer initial text is cut in the document (never
/// mid-character); `maxLength` still reports the title's own limit and the
/// answer path truncates what goes back, so nothing the title reads is lost.
const KEYBOARD_TEXT_JSON_MAX_BYTES: usize = 8 * 1024;

/// Appends `value` as one complete JSON string literal.
fn push_json_string(out: &mut String, value: &str) {
    out.push('"');
    push_json_string_body(out, value, usize::MAX);
    out.push('"');
}

/// Appends the body of a JSON string literal, stopping before `max_bytes` of
/// escaped body have been written. Characters JSON requires to be escaped are
/// escaped; a character is never split. Returns whether the whole value fit.
fn push_json_string_body(out: &mut String, value: &str, max_bytes: usize) -> bool {
    let mut written = 0usize;
    for character in value.chars() {
        let cost = match character {
            '"' | '\\' => 2,
            '\n' | '\r' | '\t' | '\u{08}' | '\u{0C}' => 2,
            // The only characters below U+0020 left are written as \u00XX.
            c if (c as u32) < 0x20 => 6,
            c => c.len_utf8(),
        };
        if written + cost > max_bytes {
            return false;
        }
        match character {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => {
                use std::fmt::Write;
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
        written += cost;
    }
    true
}

/// The JSON `valid` value of a request's confirming-button rule. The app maps
/// these names back to the same checks `Request::accepts` makes.
fn keyboard_valid_name(valid: zakuro_core::services::keyboard::Valid) -> &'static str {
    use zakuro_core::services::keyboard::Valid;
    match valid {
        Valid::Anything => "anything",
        Valid::NotEmpty => "notEmpty",
        Valid::NotEmptyNotBlank => "notEmptyNotBlank",
        Valid::NotBlank => "notBlank",
        Valid::FixedLength => "fixedLength",
    }
}

/// The JSON document [`zk_keyboard_request_json`] returns for one request:
/// `{"schema":1,"hint":…,"text":…,"maxLength":…,"buttons":[…],"valid":"…"}`.
/// The buttons are left to right; the last one confirms, as in the applet.
fn keyboard_request_json(request: &zakuro_core::services::keyboard::Request) -> String {
    // Shrinking the initial-text budget is the only way the document can be
    // shortened without breaking the JSON; the hint and labels cannot normally
    // reach the cap on their own.
    let mut text_budget = KEYBOARD_TEXT_JSON_MAX_BYTES;
    loop {
        let json = keyboard_request_json_with_text_budget(request, text_budget);
        if json.len() <= KEYBOARD_JSON_MAX_BYTES {
            return json;
        }
        if text_budget == 0 {
            // Cannot happen with the applet's fixed-size fields; stay valid and
            // bounded if a future applet grows them.
            return "{\"schema\":1,\"hint\":\"\",\"text\":\"\",\"maxLength\":0,\"buttons\":[],\"valid\":\"anything\"}".to_owned();
        }
        text_budget /= 2;
    }
}

/// One build of the keyboard JSON document with `text_budget` escaped bytes for
/// the initial text.
fn keyboard_request_json_with_text_budget(
    request: &zakuro_core::services::keyboard::Request,
    text_budget: usize,
) -> String {
    let mut json = String::with_capacity(256);
    json.push_str("{\"schema\":1,\"hint\":");
    push_json_string(&mut json, &request.hint);
    json.push_str(",\"text\":");
    json.push('"');
    push_json_string_body(&mut json, &request.text, text_budget);
    json.push('"');
    json.push_str(",\"maxLength\":");
    json.push_str(&request.max_length.to_string());
    json.push_str(",\"buttons\":[");
    for (index, label) in request.buttons.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        push_json_string(&mut json, label);
    }
    json.push_str("],\"valid\":\"");
    json.push_str(keyboard_valid_name(request.valid));
    json.push_str("\"}");
    json
}

/// Stores `json` as the calling thread's keyboard document and returns a pointer
/// to it, owned by this library exactly like [`zk_last_error`]'s pointer.
fn set_keyboard_json(json: String) -> *const c_char {
    // Escape interior NULs so `CString::new` cannot fail: no panic across FFI.
    let json = CString::new(json.replace('\0', "\\0")).unwrap_or_default();
    match KEYBOARD_JSON.try_with(|slot| {
        let mut slot = slot.borrow_mut();
        *slot = json;
        slot.as_ptr()
    }) {
        Ok(pointer) => pointer,
        // TLS is gone during teardown; report "no request" instead of panicking.
        Err(_) => ptr::null(),
    }
}

/// The text [`zk_recompiled_status`] returns: whether the loaded system runs the
/// code linked into this build, and why not when it does not.
///
/// Split out from the FFI entry point so host unit tests can build a `System`
/// with placeholder linked tables and check the wording without a ROM.
fn recompiled_status_text(system: *mut c_void) -> String {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`; only
    // read here, on the caller's serial queue.
    let Some(system) = (unsafe { (system as *mut System).as_ref() }) else {
        return "no system: zk_recompiled_status needs a handle returned by zk_create".to_owned();
    };
    let linked = system
        .config
        .linked
        .as_ref()
        .map(|linked| linked.program_id());
    let rom = system.title.as_ref().map(|title| title.program_id());

    if let Some(library) = &system.recompiled {
        let fallbacks = library.fallbacks();
        let interpreted = system.interpreted_instructions.saturating_add(fallbacks);
        let total = interpreted.saturating_add(system.recompiled_instructions);
        let percent = if total == 0 {
            0.0
        } else {
            interpreted as f64 * 100.0 / total as f64
        };
        let title = linked.map_or_else(|| "unknown".to_owned(), |id| format!("{id:016X}"));
        return format!(
            "AOT active: linked code for title {title}, {}, {fallbacks} instruction fallbacks, \
             interpreted {percent:.2}% of {total} instructions",
            library.describe(),
        );
    }

    if !cfg!(feature = "linked") {
        // A GamePack can register at run time in this interpreter-only build;
        // when the loader still did not run its code, name the pack's title and
        // the recorded reason instead of claiming there is no AOT code.
        if let Some(title) = gamepack::registered_title_id() {
            let detail = linked_refusal().unwrap_or_else(|| {
                "the loader did not accept the game package; look for the zk[WARN] lines in \
                 the log for the reason (title/ABI mismatch, or a pack for another game)"
                    .to_owned()
            });
            return format!(
                "interpreting: the game package for title {title:016X} was registered but not \
                 accepted: {detail}"
            );
        }
        return "interpreting: interpreter-only build, no linked code is compiled in".to_owned();
    }
    let Some(linked) = linked else {
        return "interpreting: this linked build handed no code to the loader".to_owned();
    };
    match rom {
        Some(rom) if rom != linked => format!(
            "interpreting: the code linked in is for title {linked:016X}, but the ROM is \
             {rom:016X}, so the loader fell back to the interpreter"
        ),
        _ => {
            let detail = linked_refusal().unwrap_or_else(|| {
                "look for the zk[WARN] lines in the log for the loader's reason (title/ABI \
                 mismatch, or an update/mod changed the code)"
                    .to_owned()
            });
            format!(
                "interpreting: the loader did not run the code linked in for title \
                 {linked:016X}: {detail}"
            )
        }
    }
}

/// The text [`zk_dlc_status`] returns: what the load attached and what it left
/// out, kept per handle by the `dlc` module.
fn dlc_status_text(system: *mut c_void) -> String {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`; only
    // read here, on the caller's serial queue.
    let Some(system) = (unsafe { (system as *mut System).as_ref() }) else {
        return "no system: zk_dlc_status needs a handle returned by zk_create".to_owned();
    };
    match dlc::report_for(system as *const System as usize) {
        Some(report) => report,
        None => "no DLC: no DLC paths were set for the load that made this system".to_owned(),
    }
}

/// Logs whether the loaded system will run the code linked into this build, so a
/// device run shows the answer even when the app does not display
/// [`zk_recompiled_status`].
fn log_linked_outcome(system: &System) {
    if let Some(library) = &system.recompiled {
        let fallbacks = library.fallbacks();
        let total = system
            .interpreted_instructions
            .saturating_add(fallbacks)
            .saturating_add(system.recompiled_instructions);
        eprintln!(
            "zk_create: AOT active: linked code, {}, {fallbacks} instruction fallbacks, {} \
             instructions ran so far",
            library.describe(),
            total,
        );
        return;
    }

    let linked = system
        .config
        .linked
        .as_ref()
        .map(|linked| linked.program_id());
    let rom = system.title.as_ref().map(|title| title.program_id());
    let reason = match (linked, rom) {
        (Some(linked), Some(rom)) if linked != rom => {
            format!(
                "the AOT code handed to the loader is for title {linked:016X}, but the ROM is \
                 {rom:016X}"
            )
        }
        (Some(_), _) => linked_refusal().unwrap_or_else(|| {
            "the loader did not accept the AOT code; check the zk[WARN] lines above".to_owned()
        }),
        (None, _) if !cfg!(feature = "linked") => match gamepack::registered_title_id() {
            Some(title) => linked_refusal().unwrap_or_else(|| {
                format!(
                    "the game package for title {title:016X} was registered but handed no usable \
                     code"
                )
            }),
            None => "this is the interpreter-only build and no game package is registered"
                .to_owned(),
        },
        (None, _) => "this linked build handed no code to the loader".to_owned(),
    };
    eprintln!("zk_create: AOT inactive: interpreting everything: {reason}");
}

/// Returns the last failure on the calling thread, or `NULL` when there is no
/// pending error.
///
/// `zk_create`, the saved-state calls (`zk_save_state_size`,
/// `zk_save_state_copy`, `zk_load_state`), the cheat calls (`zk_cheats_load`,
/// `zk_cheats_save`, `zk_cheats_set_enabled`), the hardware switches and the
/// presenter calls, `zk_set_dlc_paths` and the console settings calls
/// (`zk_set_region`, `zk_set_country`, `zk_set_language`, `zk_set_birthday`,
/// `zk_set_texture_sampling`, `zk_set_camera_frame`, `zk_set_amiibo_path`,
/// `zk_set_username`, `zk_set_mac`, `zk_set_play_coins`, `zk_set_steps_per_hour`)
/// record their failures here; a successful `zk_create`, state measurement/copy/load or cheat
/// load/save/enable clears the message.
///
/// The returned pointer is owned by this library and remains valid until the
/// next call that records or clears an error on **the same thread**. Copy the
/// text (for example `String(cString:)` in Swift) if it must outlive that; never
/// free it. A failure recorded on a background queue can only be read back on
/// that same thread.
#[no_mangle]
pub extern "C" fn zk_last_error() -> *const c_char {
    match LAST_ERROR.try_with(|slot| {
        let slot = slot.borrow();
        if slot.as_bytes().is_empty() {
            ptr::null()
        } else {
            slot.as_ptr()
        }
    }) {
        Ok(pointer) => pointer,
        // TLS is gone during teardown; report "no error" instead of panicking.
        Err(_) => ptr::null(),
    }
}

/// Master logging switch for the runtime side (the app's Settings -> Debug
/// toggle): 0 silences every `log` record the runtime would write to stderr,
/// including the periodic perf summary; nonzero restores info-level logging.
/// The app gates its own log the same way, so one switch covers both sides.
#[no_mangle]
pub extern "C" fn zk_set_logging_enabled(enabled: i32) {
    perf::set_logging_enabled(enabled != 0);
}

/// 1 when AOT code is available for the next [`zk_create`]: either one game's
/// recompiled tables linked in at build time (`--features linked`, see
/// `scripts/README.md`) or a GamePack dylib registered at run time
/// ([gamepack]), 0 for a shell with neither.
#[no_mangle]
pub extern "C" fn zk_linked_code() -> i32 {
    if cfg!(feature = "linked") || gamepack::registered_title_id().is_some() {
        1
    } else {
        0
    }
}

/// The 3DS title ID (`0004xxxxxxxxxxxx`) of the AOT code this build will hand
/// the next [`zk_create`]: the statically linked title, or the GamePack
/// registered at run time, or 0 when there is no AOT code.
///
/// The loader compares it with the title in the ROM: a mismatch logs a warning
/// and interprets everything rather than running code meant for another game.
#[no_mangle]
pub extern "C" fn zk_linked_program_id() -> u64 {
    #[cfg(feature = "linked")]
    if let Some(id) = linked::program_id() {
        return id;
    }
    gamepack::registered_title_id().unwrap_or(0)
}

/// Loads a decrypted `.3ds` / `.cci` and returns an opaque `System*`.
///
/// Returns `NULL` on failure; read [`zk_last_error`] on the same thread for the
/// reason. On success the thread's last error is cleared.
///
/// This is also where the diagnostics start: it installs the stderr logger that
/// forwards Zakuro's own records, logs whether the code linked into this build
/// (if any) is running, checks the DLC paths [`zk_set_dlc_paths`] stored
/// against the base game before the loader reads them, applies the console
/// settings and camera frame the [`settings`] calls stored, and resets the
/// frame-time window reported by [`zk_last_frame_micros`] and the periodic
/// `zk_perf` line.
#[no_mangle]
pub extern "C" fn zk_create(rom: *const c_char, data_dir: *const c_char) -> *mut c_void {
    create_system(rom, data_dir, None, false)
}

/// Shared body of [`zk_create`] and [`presenter::zk_create_presented`].
///
/// `device` is the Vulkan device a presenter offers for the renderer to share
/// (`None` = no presenter: the loader makes its own and screens are read back);
/// `presented` also forces the hardware renderer on, because a presented system
/// must draw on the device it will show from. Everything else, including the
/// error contract, is `zk_create`'s.
pub(crate) fn create_system(
    rom: *const c_char,
    data_dir: *const c_char,
    device: Option<Arc<SharedDevice>>,
    presented: bool,
) -> *mut c_void {
    let rom = match cpath(rom) {
        Ok(rom) => rom,
        Err(CPathError::Null) => {
            set_last_error("zk_create: rom path is NULL");
            return ptr::null_mut();
        }
        Err(CPathError::NotUtf8) => {
            set_last_error("zk_create: rom path is not valid UTF-8");
            return ptr::null_mut();
        }
    };

    // `data_dir` is optional: `NULL` means "use Zakuro's default data directory".
    let data_dir = match cpath(data_dir) {
        Ok(path) => Some(path),
        Err(CPathError::Null) => None,
        Err(CPathError::NotUtf8) => {
            set_last_error("zk_create: data_dir path is not valid UTF-8");
            return ptr::null_mut();
        }
    };

    // The loader explains a linked-code fallback through `log`, and an iOS app
    // installs no logger: without this those records are dropped and the only
    // device-side clue is `zk_recompiled` returning 0. Forward them to stderr,
    // where `idevicesyslog` sees them.
    perf::install_logger();
    // A new system gets a fresh frame-time window; the old system's counters
    // mean nothing for it.
    perf::reset();
    clear_linked_refusal();

    let mut config = Config::default();
    config.data_dir = data_dir;
    config.update = update_path();
    if let Some(update) = config.update.as_ref() {
        if update.is_file() {
            eprintln!("zk_create: update CIA {}", update.display());
        } else {
            eprintln!("zk_create: update path {} does not exist; loading the base game", update.display());
        }
    }
    // DLC the app offered for this load. Every file is checked against the base
    // game (its title id low half, decryption and readable contents) before the
    // loader reads it, so a refused file never reaches Config.dlc; the reasons
    // are logged here and reported by zk_dlc_status. DLC is data-only: it is
    // read through its RomFS and never executed, so the AOT-only path stands.
    let dlc_paths = dlc::pending_paths();
    let mut dlc_rejections: Vec<String> = Vec::new();
    let mut dlc_notes: Vec<String> = Vec::new();
    if !dlc_paths.is_empty() {
        let preflight = dlc::preflight(&rom, &dlc_paths);
        config.dlc = preflight.accepted;
        dlc_rejections = preflight.rejected;
        dlc_notes = preflight.noted;
        for line in &dlc_rejections {
            eprintln!("zk_create: DLC left out: {line}");
        }
        for line in &dlc_notes {
            eprintln!("zk_create: DLC note: {line}");
        }
        eprintln!(
            "zk_create: {} of {} DLC file(s) passed the preflight; DLC is data-only (read \
             through its RomFS, never executed), so the AOT-only path is unchanged",
            config.dlc.len(),
            dlc_paths.len()
        );
    }
    // A presented load draws on the presenter's device and always asks for the
    // GPU renderer (the app shows the screens through its Metal layer). A plain
    // load follows the build/runtime switch above: the loader makes the Vulkan
    // device itself and falls back to software, logging why, when it can't. On
    // iOS that usually means MoltenVK is not where Zakuro's `instance::entry`
    // looks: METAL.md has the small upstream patch for it.
    config.hardware_renderer = presented || hardware_requested();
    config.device = device;
    // Texture packs are on by default (upstream's default too): the loader looks
    // in data_dir/mods/<title id>/textures, laid out like Citra/Azahar, and
    // reads nothing when the folder has no pack. They need the host-GPU
    // renderer; with the software renderer the loader warns and leaves a pack
    // out. zk_set_texture_packs flips this for the next load.
    config.texture_packs = texture_packs_enabled();
    // iOS forbids executable memory: no JIT, no recompiled-code discovery here.
    config.find_recompiled = false;
    // The internal render resolution of the host-GPU renderer (1x = the
    // console's own 400×240). The loader builds the renderer while it loads, so
    // this is where a new scale takes effect: there is no run-time rebuild of a
    // loaded system's renderer, and the software renderer stays at 1x.
    config.resolution = render_scale();
    // The console settings from the app's Settings pages: region (which beats
    // the title's product code once the loader has read it), country, language,
    // clock, birthday, texture sampling and right-eye rendering. Their defaults
    // change nothing, and they only pick values the guest reads or the renderer
    // samples with.
    settings::apply(&mut config);
    settings::log_applied();
    // The amiibo the App loaded is live: the nfc service reads the shared store
    // on every scan, so loading/clearing one takes effect while a title runs.
    config.amiibo = Some(settings::amiibo_store().clone());

    // One game's AOT code can be linked into the app instead (`scripts/README.md`). The
    // loader checks its title ID and interface version, and interprets instead
    // when they do not match.
    #[cfg(feature = "linked")]
    {
        match linked::describe_tables() {
            Some(tables) => eprintln!("zk_create: linked build, {tables}"),
            None => eprintln!(
                "zk_create: linked build without a title ID (ZAKURO_LINKED_PROGRAM_ID), \
                 interpreting everything"
            ),
        }
        match linked::code() {
            Some(code) => {
                // Check the tables here as well as in the loader: this records
                // the reason `zk_recompiled_status` reports, and the loader's
                // own warning is forwarded to stderr by the logger above.
                match zakuro_core::recompiled::Library::linked(&code) {
                    Ok(library) => eprintln!(
                        "zk_create: recomp-abi accepted the linked tables: {}",
                        library.describe()
                    ),
                    Err(error) => {
                        let reason = format!(
                            "the linked tables were built for an interface version this Zakuro \
                             refuses: {error}"
                        );
                        eprintln!("zk_create: {reason}; the loader will interpret everything");
                        set_linked_refusal(reason);
                    }
                }
                config.linked = Some(code);
            }
            None => eprintln!(
                "zk_create: no linked tables to hand the loader (missing title ID), \
                 interpreting everything"
            ),
        }
    }
    #[cfg(not(feature = "linked"))]
    eprintln!("zk_create: interpreter-only build, no linked code is compiled in");

    // A per-game AOT GamePack dylib may have registered its tables at run time
    // (AOT-first shell, builder/README.md section 6). This is the AOT source
    // of the interpreter-only shell; a statically linked build keeps precedence
    // because its compile-time title check is stricter.
    if config.linked.is_none() {
        if let Some(title_id) = gamepack::registered_title_id() {
            match gamepack::registered_code() {
                Some(code) => {
                    eprintln!(
                        "zk_create: game package registered for title {title_id:016X}, handing \
                         its AOT code to the loader"
                    );
                    match zakuro_core::recompiled::Library::linked(&code) {
                        Ok(library) => eprintln!(
                            "zk_create: recomp-abi accepted the game package tables: {}",
                            library.describe()
                        ),
                        Err(error) => {
                            let reason = format!(
                                "the game package tables were built for an interface version \
                                 this Zakuro refuses: {error}"
                            );
                            eprintln!("zk_create: {reason}; the loader will interpret everything");
                            set_linked_refusal(reason);
                        }
                    }
                    config.linked = Some(code);
                }
                None => eprintln!(
                    "zk_create: a game package is registered for title {title_id:016X} but its \
                     tables are unusable"
                ),
            }
        }
    }

    // The pack's host entry point must stay resolvable from a dlopen()ed pack
    // even though the app never calls it directly: taking its address in code
    // this app does call keeps the linker from dropping the symbol.
    let _ = std::hint::black_box(gamepack::zk_register_gamepack as *const () as usize);

    match loader::load(&rom, config) {
        Ok(system) => {
            clear_last_error();
            // Sampling guest PCs costs a branch per guest step, so only the
            // diagnostic `profiling` build starts it on its own; the app can
            // start it at run time with `zk_profiler_start`.
            #[cfg(feature = "profiling")]
            let system = {
                let mut system = system;
                system.enable_profiler();
                eprintln!("zk_create: profiling build, sampling guest PCs from the first frame");
                system
            };
            let mut system = system;
            // A Local Play room the product page opened or joined (0.6.1) is
            // handed to the title so its UDS HLE goes through it. Without a
            // room this stores None, exactly the 0.6.0 behaviour: a title sees
            // wireless off.
            room::attach(&mut system);
            // The cameras the title sees: the source is live and per camera, so
            // pictures sent while the title runs (zk_set_camera_frame) show up on
            // its next camera capture without a reload. A camera the app set none
            // for gives black frames (the "no camera" choice), and with none set
            // at all every camera does.
            system.camera = Some(Box::new(settings::camera_source()));
            if !settings::camera_summary().starts_with("none") {
                eprintln!(
                    "zk_create: camera: the app's per-camera pictures ({}) are the camera source (no physical camera)",
                    settings::camera_summary()
                );
            }
            log_linked_outcome(&system);
            log_hardware_outcome(&system);
            log_presentation_outcome(&system, presented);
            log_texture_pack_outcome(&system);
            // The DLC report for this load, kept with the handle so
            // zk_dlc_status answers for it even after the pending paths change.
            let dlc_report = if dlc_paths.is_empty() {
                None
            } else {
                let report = dlc::report(&system, &dlc_rejections, &dlc_notes);
                eprintln!("zk_create: {report}");
                Some(report)
            };
            let handle = Box::into_raw(Box::new(system)) as *mut c_void;
            if let Some(report) = dlc_report {
                dlc::remember_report(handle as usize, report);
            }
            handle
        }
        Err(error) => {
            let message = format!("zk_create: failed to load {}: {error}", rom.display());
            eprintln!("{message}");
            set_last_error(message);
            ptr::null_mut()
        }
    }
}

/// Runs one frame. 0 = completed, 1 = exited, -1 = faulted, -2 = bad handle.
///
/// The call's duration is what [`zk_last_frame_micros`] reports, and every
/// [`perf::DEFAULT_LOG_INTERVAL`] frames the library logs a `zk_perf` line
/// splitting that time into emulated CPU, software GPU, screen read and audio.
#[no_mangle]
pub extern "C" fn zk_run_frame(system: *mut c_void) -> i32 {
    if system.is_null() {
        return -2;
    }
    // SAFETY: `system` is a live pointer returned by `zk_create` (a leaked
    // `Box<System>`). The C ABI requires serial calls, so no other `&mut` to the
    // same `System` exists; only `zk_destroy` frees it.
    let system = unsafe { &mut *(system as *mut System) };
    let started = Instant::now();
    let result = match system.run_frame() {
        FrameOutcome::Completed => 0,
        FrameOutcome::Exited => 1,
        FrameOutcome::Faulted => -1,
    };
    perf::record_frame(system, started.elapsed(), result);
    result
}

/// Microseconds the last [`zk_run_frame`] call took, 0 before the first frame.
///
/// The app can read this every frame for a HUD; the periodic `zk_perf` line
/// gives the same number as an average. A frame that returns early because the
/// handle is `NULL` is not timed.
#[no_mangle]
pub extern "C" fn zk_last_frame_micros() -> u64 {
    perf::last_frame_micros()
}

/// Microseconds the software GPU (the `gpu` column of the periodic `zk_perf`
/// line) spent walking command lists inside the last [`zk_run_frame`], 0 before
/// the first frame.
///
/// The app reads it after every frame to split `run` into the command walk and
/// the emulated CPU/HLE time, so a device diagnostics report can tell a
/// CPU-bound scene from a pipeline-compile spike. The rest of
/// [`zk_last_frame_micros`] is that CPU/HLE work. The first frame after a load
/// carries the boot cost, exactly like [`zk_last_frame_micros`].
#[no_mangle]
pub extern "C" fn zk_last_frame_gpu_busy_micros() -> u64 {
    perf::last_frame_gpu_busy_micros()
}

/// Microseconds per frame the GPU itself executed over the last `zk_perf`
/// window, from the renderer's own timestamp queries, 0 while they are not
/// measured.
///
/// This is the GPU execution time (what the system Metal HUD shows), not the
/// host time the command walk took (`zk_last_frame_gpu_busy_micros`). The
/// timings are off unless `ZAKURO_GPU_TIMES=1` was set before the load, so
/// read `zk_gpu_timing_status` first a diagnostic report says anything about
/// the number. It is an average over the last window of
/// [`perf::DEFAULT_LOG_INTERVAL`] frames and lags by at most one window.
#[no_mangle]
pub extern "C" fn zk_gpu_exec_micros_per_frame() -> u64 {
    perf::last_gpu_exec_micros_per_frame()
}

/// 1 when the renderer measures the GPU's own execution times (the diagnostic
/// switch is on and the device counts timestamps), 0 otherwise.
#[no_mangle]
pub extern "C" fn zk_gpu_timing_status() -> i32 {
    i32::from(perf::gpu_times_enabled())
}

/// The last window's full GPU breakdown as one line of text, or nothing while
/// the GPU's times are not measured.
///
/// The line starts `zk_gpu:` and has the execution time per frame, the render
/// passes, barriers and draws it took, the host's waits for the GPU, the time
/// per kind of work the renderer changed to (`draw`, `upload`, `clear`,
/// `copy`, `barrier`, ...) and, when the device keeps pipeline statistics, the
/// vertices, primitives, fragments and compute invocations it shaded per
/// frame. Copy it into the diagnostics report for a device A/B.
///
/// Writes at most `capacity - 1` bytes plus a terminating NUL and returns the
/// bytes written without the NUL; a shorter buffer truncates the line. Copy it
/// (for example `String(cString:)` in Swift) rather than keeping the pointer.
///
/// # Safety
///
/// `out` must point at `capacity` writable bytes, or be `NULL` (then nothing
/// is written and the line's length is returned).
#[no_mangle]
pub extern "C" fn zk_gpu_times_line(out: *mut c_char, capacity: usize) -> usize {
    let text = perf::gpu_times_line();
    if out.is_null() || capacity == 0 {
        return text.len();
    }
    let bytes = text.as_bytes();
    let keep = bytes.len().min(capacity - 1);
    // SAFETY: the caller promises `capacity` writable bytes at `out`, and
    // `keep` is at most `capacity - 1`, so the NUL fits too.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, keep);
        *out.add(keep) = 0;
    }
    keep
}

/// 1 when this `System` is running 3dsrecomp code, 0 when the interpreter runs
/// everything (no recompiled code for the title, or the loader refused it).
///
/// For QA logs and performance triage: an AOT build that reports 0 here is
/// interpreting, which is slow, not broken. This reports the loader's decision
/// for the handle, not the build: [`zk_linked_code`] says what was compiled in,
/// and [`zk_recompiled_status`] explains a 0 and reports how much of the work
/// actually went through the linked code.
#[no_mangle]
pub extern "C" fn zk_recompiled(system: *mut c_void) -> i32 {
    if system.is_null() {
        return 0;
    }
    // SAFETY: see `zk_run_frame`: a live handle, read-only, on the serial queue.
    let system = unsafe { &*(system as *const System) };
    if system.recompiled.is_some() {
        1
    } else {
        0
    }
}

/// Explains, in one line, whether this `System` runs the code linked into this
/// build and why not when it does not: no linked code, a title or interface
/// mismatch, or an update/mod that changed the game's code.
///
/// The pointer is owned by this library and remains valid until the next
/// [`zk_recompiled_status`] or [`zk_profiler_hot_spots`] call **on the same
/// thread**; copy the text (for example `String(cString:)` in Swift). It is
/// never `NULL` in practice, but treat `NULL` as "no text".
///
/// Unlike [`zk_last_error`], this is a status, not a failure: a `NULL` handle
/// gets a readable line instead of an error. Call it on the runtime's serial
/// queue, like every other call taking a handle.
#[no_mangle]
pub extern "C" fn zk_recompiled_status(system: *mut c_void) -> *const c_char {
    set_status_text(recompiled_status_text(system))
}

/// What the runtime did with the DLC paths set for this system's load, in one
/// line: every CIA it attached (title id, version, path and the content indexes
/// it holds) and every file it left out with the reason (encrypted, a base game
/// or update CIA, another game's DLC, incomplete).
///
/// A refused file never fails the load: the base game runs without it, and this
/// line tells the app which files to show as unavailable and why. The pointer is
/// owned by this library and remains valid until the next status call on the
/// same thread; copy it (`String(cString:)` in Swift), do not free it. A NULL
/// handle gets a readable line instead of an error, like
/// [`zk_recompiled_status`]. Call it on the runtime's serial queue.
///
/// The report belongs to the load that made the handle: changing
/// [`zk_set_dlc_paths`] afterwards does not change it, and a new
/// `zk_create` is needed for new DLC to attach.
#[no_mangle]
pub extern "C" fn zk_dlc_status(system: *mut c_void) -> *const c_char {
    set_status_text(dlc_status_text(system))
}

/// Starts the guest-PC sampling profiler for this `System`.
///
/// Returns 0 on success, -1 for a `NULL` handle. Sampling costs a little per
/// guest step; call it only while diagnosing, not for a release run. Once on,
/// it stays on and the sampled addresses accumulate (they are cumulative, not
/// per window): read them with [`zk_profiler_hot_spots`], and the `profiling`
/// build also puts the hottest few in every `zk_perf` line.
#[no_mangle]
pub extern "C" fn zk_profiler_start(system: *mut c_void) -> i32 {
    if system.is_null() {
        return -1;
    }
    // SAFETY: see `zk_run_frame`: a live handle on the serial queue, exclusive.
    let system = unsafe { &mut *(system as *mut System) };
    system.enable_profiler();
    eprintln!("zk_profiler_start: sampling guest PCs, read them with zk_profiler_hot_spots");
    0
}

/// The hottest `count` sampled guest locations as text, one `thread 0xPC hits`
/// line each, most frequent first.
///
/// Empty when the profiler has not run ([`zk_profiler_start`] or the
/// `profiling` build) or has no samples yet. Function names are not available
/// for guest addresses, so the PC is what a symbol map of `libgame.a` matches.
/// `count` is capped at 100; the pointer contract is [`zk_recompiled_status`]'s.
#[no_mangle]
pub extern "C" fn zk_profiler_hot_spots(system: *mut c_void, count: u32) -> *const c_char {
    // SAFETY: see `zk_recompiled`: a live handle, read-only, on the serial queue.
    let text = (unsafe { (system as *mut System).as_ref() }).map_or_else(String::new, |system| {
        perf::format_hot_spots(system, (count as usize).min(100))
    });
    set_status_text(text)
}

/// Makes a Vulkan device the way [`zk_create`] will with hardware rendering on,
/// and drops it again: the preflight for the MoltenVK spike.
///
/// Returns 0 when a device was made, -1 when it wasn't. The reason goes to
/// [`zk_last_error`] and the log; on iOS it is usually that MoltenVK is not
/// linked, not where Zakuro's `instance::entry` looks, or that the app's
/// `ZAKURO_VULKAN_LIBRARY` names a library that does not load. No game and no
/// `System` are needed. Call it before [`zk_create`], on the same serial queue
/// as every other handle call, and treat the device it makes as a diagnostic:
/// each system makes its own when it loads.
#[no_mangle]
pub extern "C" fn zk_hardware_probe() -> i32 {
    match zakuro_gpu::SharedDevice::new() {
        Ok(device) => {
            drop(device);
            clear_last_error();
            set_hardware_probe("a Vulkan device was made");
            eprintln!(
                "zk_hardware_probe: a Vulkan device was made, the 3D can draw on the host GPU"
            );
            0
        }
        Err(error) => {
            let message = format!("zk_hardware_probe: no Vulkan device: {error}");
            eprintln!("{message}");
            set_last_error(message);
            set_hardware_probe("no Vulkan device (METAL.md has the spike steps)");
            -1
        }
    }
}

/// Draws the 3D on the host GPU (Vulkan; MoltenVK over Metal on iOS) for the
/// systems [`zk_create`] makes from now on, or in software again with
/// `enabled = 0`.
///
/// The switch is process-wide and does not touch a system already loaded: pass
/// it before the load. Even when on, a device that cannot start (no MoltenVK,
/// a GPU without what the renderer needs) falls back to software by itself,
/// logging why. Returns 0. [`zk_hardware_status`] says what a loaded system
/// actually ended up using; `METAL.md` covers the paths and the spike.
#[no_mangle]
pub extern "C" fn zk_set_hardware_renderer(enabled: i32) -> i32 {
    HARDWARE_SETTING.store(
        if enabled != 0 {
            HARDWARE_ON
        } else {
            HARDWARE_OFF
        },
        Ordering::Relaxed,
    );
    eprintln!(
        "zk_set_hardware_renderer: hardware rendering {} for the next zk_create",
        if enabled != 0 { "on" } else { "off" }
    );
    0
}

/// Sets the internal resolution the 3D renderer draws at for the systems
/// [`zk_create`] and [`presenter::zk_create_presented`] load from now on: `1`
/// (the default) is the 3DS's own 400×240, `4` is 1600×960.
///
/// The value goes into `Config.resolution` on the next load. Zakuro builds the
/// renderer while it loads a system, so a change never rebuilds the renderer of
/// a system already loaded (there is no run-time renderer rebuild): destroy the
/// system and call `zk_create`/`zk_create_presented` again for the new scale to
/// take effect. The setting is process-wide and independent of the
/// hardware/software renderer switch, but only the host-GPU renderer uses it:
/// the software PICA200 always draws at 1x. A higher scale costs GPU time and
/// memory, and the presenter scales the larger screens down to its layer.
///
/// Returns 0, or -1 when `scale` is outside 1..=10; the setting is then
/// unchanged and the reason goes to [`zk_last_error`] on the calling thread.
#[no_mangle]
pub extern "C" fn zk_set_render_scale(scale: u32) -> i32 {
    if !store_render_scale(scale) {
        let message = format!(
            "zk_set_render_scale: scale {scale} is outside {MIN_RENDER_SCALE}..={MAX_RENDER_SCALE}"
        );
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    }
    eprintln!(
        "zk_set_render_scale: the next load draws the 3D at {scale}x ({}x{} internally); a \
         loaded system keeps its scale",
        400 * scale,
        240 * scale
    );
    0
}

/// A-reduced runtime resolution change: rebuild the loaded host-GPU renderer at
/// a new internal scale, keeping the emulated console, guest memory, AOT code
/// and save-state data untouched. The presenter/swapchain and the app's drawable
/// are not rebuilt; only the internal 3D renderer changes.
///
/// Call on the runtime serial queue, between zk_run_frame calls, with the frame
/// loop stopped (the in-game menu/pause boundary). The runtime flushes dirty GPU
/// surfaces back to guest memory, drops the old renderer, builds the new one on
/// the same device/pipeline cache, and updates Config.resolution. On failure the
/// old scale is restored and a non-zero result leaves the system usable.
///
/// The process-wide setting is updated on success, so the next load uses the
/// same scale. Returns 0, or -1 with the reason in zk_last_error on the calling
/// thread. The software renderer keeps its scale for the next load; this call
/// reports that a reload is needed instead of pretending to switch.
#[no_mangle]
pub extern "C" fn zk_apply_render_scale(system: *mut c_void, scale: u32) -> i32 {
    if !(MIN_RENDER_SCALE..=MAX_RENDER_SCALE).contains(&scale) {
        let message = format!(
            "zk_apply_render_scale: scale {scale} is outside {MIN_RENDER_SCALE}..={MAX_RENDER_SCALE}"
        );
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    }
    if system.is_null() {
        set_last_error("zk_apply_render_scale: NULL system handle");
        return -1;
    }
    // SAFETY: same contract as zk_run_frame: a live pointer returned by zk_create
    // and serial runtime-queue calls, so no other &mut aliases it.
    let system = unsafe { &mut *(system as *mut System) };
    match system.reload_hardware_renderer(scale) {
        Ok(name) => {
            // Successful switch: future loads and the process-wide setting agree.
            let _ = store_render_scale(scale);
            eprintln!("zk_apply_render_scale: now drawing the 3D at {scale}x ({name})");
            0
        }
        Err(error) => {
            let message = format!("zk_apply_render_scale: {error}");
            eprintln!("{message}");
            set_last_error(message);
            -1
        }
    }
}

/// Points the next zk_create/zk_create_presented at a decrypted update CIA.
///
/// NULL or an empty string clears the update, so the base game loads alone.
/// The update is only read if its low title ID matches the base game's; the
/// loader logs and plays without it otherwise. The AOT GamePack has to be built
/// from the update's content 0, because the update replaces the executable code.
#[no_mangle]
pub extern "C" fn zk_set_update_path(path: *const c_char) -> i32 {
    let next = match cpath(path) {
        Ok(path) if path.as_os_str().is_empty() => None,
        Ok(path) => Some(path),
        Err(CPathError::Null) => None,
        Err(CPathError::NotUtf8) => {
            set_last_error("zk_set_update_path: path is not valid UTF-8");
            return 1;
        }
    };
    match next {
        Some(path) => {
            eprintln!("zk_set_update_path: the next load will attach update {}", path.display());
            if let Ok(mut slot) = UPDATE_PATH.lock() {
                *slot = Some(path);
            }
        }
        None => {
            eprintln!("zk_set_update_path: the next load plays the base game alone");
            if let Ok(mut slot) = UPDATE_PATH.lock() {
                *slot = None;
            }
        }
    }
    0
}

/// Sets the decrypted DLC CIAs the next zk_create/zk_create_presented loads
/// with, or clears them.
///
/// `paths` is `count` NUL-terminated UTF-8 paths to the title's decrypted DLC
/// CIAs, in the order the app found them. The launcher pushes them to
/// Documents/Games/<BASE_TITLE_ID>/dlc/ and the app owns that layout: it
/// discovers the files and passes their paths here. `paths` NULL or `count` 0
/// clears the setting, so the next load runs the base game without DLC.
///
/// The paths are only stored here; the next load checks every file before the
/// loader reads it, against the base game's title id **low half** (a game and
/// its DLC differ only in the title id's high half, the loader's own
/// `same_game` rule) and for a readable, decrypted RomFS. An encrypted file, a
/// base game or update CIA (which carries executable code), another game's DLC
/// and a file holding none of its contents are refused and logged, never
/// attached; the base game still loads, so a refused file is a status
/// ([zk_dlc_status]) rather than a failed create. DLC is data-only: its bytes
/// are read through the RomFS and never executed, so the AOT-only path stands.
///
/// The setting is process-wide and applies to the next load; a loaded system
/// keeps the DLC it started with. It is like zk_set_update_path in that it is
/// read by the load and never touches a system already running.
///
/// Returns 0 on success; -1 for a NULL path array with a non-zero count, a
/// NULL, non-UTF-8 or empty path, or more files than a title may attach (64).
/// The setting is then left unchanged and the reason is in [zk_last_error] on
/// the calling thread.
#[no_mangle]
pub extern "C" fn zk_set_dlc_paths(paths: *const *const c_char, count: u32) -> i32 {
    let count = count as usize;
    if count == 0 {
        dlc::store_paths(Vec::new());
        eprintln!("zk_set_dlc_paths: no DLC for the next load");
        return 0;
    }
    if paths.is_null() {
        let message = "zk_set_dlc_paths: the path array is NULL but the count is not zero";
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    }
    if count > dlc::MAX_DLC_FILES {
        let message = format!(
            "zk_set_dlc_paths: {count} files is more than the {} a title may attach",
            dlc::MAX_DLC_FILES
        );
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    }
    let mut next = Vec::with_capacity(count);
    for index in 0..count {
        // SAFETY: the caller passes an array of `count` NUL-terminated string
        // pointers that stays valid for the duration of this call. The pointer
        // is read, not retained.
        let pointer = unsafe { *paths.add(index) };
        let Some(path) = read_c_string(pointer) else {
            let message = format!("zk_set_dlc_paths: path {index} is NULL or not valid UTF-8");
            eprintln!("{message}");
            set_last_error(message);
            return -1;
        };
        if path.is_empty() {
            let message = format!("zk_set_dlc_paths: path {index} is empty");
            eprintln!("{message}");
            set_last_error(message);
            return -1;
        }
        next.push(PathBuf::from(path));
    }
    eprintln!(
        "zk_set_dlc_paths: the next load checks {count} DLC file(s) against the base game"
    );
    dlc::store_paths(next);
    0
}

/// Turns texture packs on (the default) or off for the systems zk_create and
/// presenter::zk_create_presented load from now on.
///
/// A pack goes in the title's mods folder under the data directory passed to
/// zk_create: data_dir/mods/<title id>/textures, the title id 16 hex digits
/// upper or lower case. Its contents are a Citra/Azahar texture pack
/// (load/textures/<title id>/): PNGs in any folders under it and an optional
/// pack.json. Only PNG is read; DDS and KTX files are left out w/ a warning.
/// Packs need the host-GPU renderer (zk_set_hardware_renderer) and only replace
/// textures the game reads from memory, never ones the GPU drew. The loader
/// reads a pack only when the folder exists, so leaving this on w/ no pack
/// changes nothing. The setting is process-wide, like the renderer switches,
/// and applies to the next load; a loaded system keeps what it started w/.
/// zk_create logs whether the pack folder is there.
///
/// Returns 0.
#[no_mangle]
pub extern "C" fn zk_set_texture_packs(enabled: i32) -> i32 {
    TEXTURE_PACKS.store(enabled != 0, Ordering::Relaxed);
    eprintln!(
        "zk_set_texture_packs: texture packs {} for the next load",
        if enabled != 0 { "on" } else { "off" }
    );
    0
}

/// Names the Vulkan library (on iOS: MoltenVK) to load, for when the app keeps
/// it where Zakuro's bundled lookup does not try.
///
/// Sets `ZAKURO_VULKAN_LIBRARY`, which the iOS build of Zakuro's
/// `instance::entry` reads before its own candidates (a small upstream patch;
/// `METAL.md` has the diff). Pass a `@rpath/`, `@executable_path/` or absolute
/// path, for example `@executable_path/Frameworks/MoltenVK.framework/MoltenVK`.
/// Call before [`zk_create`]. Returns 0, or -1 for a NULL or non-UTF-8 path.
#[no_mangle]
pub extern "C" fn zk_set_vulkan_library(path: *const c_char) -> i32 {
    let Some(path) = read_c_string(path) else {
        set_last_error("zk_set_vulkan_library: path is NULL or not valid UTF-8");
        return -1;
    };
    // SAFETY: `set_var` has no memory-safety preconditions on this target; the
    // environment is read by Zakuro's renderer on the next `zk_create`, which
    // the caller must not have started yet (the ABI is serial anyway).
    std::env::set_var("ZAKURO_VULKAN_LIBRARY", &path);
    eprintln!("zk_set_vulkan_library: Vulkan/MoltenVK will be loaded from {path}");
    0
}

/// The renderer's own switches this ABI lets the app set before a load, so a
/// device can A/B them without rebuilding the IPA.
///
/// `name` is one of the keys here; `value` is the string the renderer reads
/// (NULL or empty unsets it again). They map to the environment variables
/// Zakuro's Vulkan renderer checks while it makes its device and draws. The
/// ones worth a spike run: `gpu_shaders` (`ZAKURO_GPU_SHADERS=1`) shades
/// vertices on the GPU instead of on the CPU, which is the default on a GPU it
/// takes for integrated, as an iPhone's is; `cpu_shaders` forces the CPU side
/// back; `static_blend` and `float_depth` compare the fallbacks. Returns 0, or
/// -1 for a NULL name, a name not in this table, or a non-UTF-8 string.
///
/// Call before [`zk_create`]: the renderer reads these once per load.
#[no_mangle]
pub extern "C" fn zk_set_hardware_option(name: *const c_char, value: *const c_char) -> i32 {
    /// The switches a device spike wants, by the name the app passes and the
    /// environment variable Zakuro's Vulkan renderer reads.
    const OPTIONS: [(&str, &str); 10] = [
        ("gpu_shaders", "ZAKURO_GPU_SHADERS"),
        ("cpu_shaders", "ZAKURO_CPU_SHADERS"),
        ("interpret_shaders", "ZAKURO_INTERPRET_SHADERS"),
        ("copy_screens", "ZAKURO_COPY_SCREENS"),
        ("present_mode", "ZAKURO_PRESENT_MODE"),
        ("gpu_times", "ZAKURO_GPU_TIMES"),
        ("wait_for_shaders", "ZAKURO_WAIT_FOR_SHADERS"),
        ("static_blend", "ZAKURO_STATIC_BLEND"),
        ("float_depth", "ZAKURO_FLOAT_DEPTH"),
        ("depth_blits", "ZAKURO_DEPTH_BLITS"),
    ];
    let Some(name) = read_c_string(name) else {
        set_last_error("zk_set_hardware_option: name is NULL or not valid UTF-8");
        return -1;
    };
    // A NULL or empty value means "unset, use the renderer's default".
    let value = read_c_string(value).filter(|value| !value.is_empty());
    let Some((_, variable)) = OPTIONS.iter().find(|(key, _)| *key == name) else {
        set_last_error(format!(
            "zk_set_hardware_option: unknown option {name:?} (known: gpu_shaders, cpu_shaders, \
             interpret_shaders, copy_screens, present_mode, gpu_times, wait_for_shaders, \
             static_blend, float_depth, depth_blits)"
        ));
        return -1;
    };
    // SAFETY: as in `zk_set_vulkan_library`, only before the renderer reads the
    // environment.
    match value {
        Some(value) => {
            std::env::set_var(variable, &value);
            eprintln!("zk_set_hardware_option: {variable} = {value}");
        }
        None => {
            std::env::remove_var(variable);
            eprintln!("zk_set_hardware_option: {variable} unset");
        }
    }
    0
}

/// Describes what this system draws the 3D on, in one line, for the HUD or the
/// log: the host GPU (Vulkan; MoltenVK over Metal on iOS) with the resolution
/// scale, a request that fell back to software, or software by choice.
///
/// With a `NULL` handle it reports the last [`zk_hardware_probe`] instead,
/// which is what the spike checks before a ROM is loaded. The pointer is owned
/// by this library like [`zk_recompiled_status`]'s: copy it (`String(cString:)`
/// in Swift), do not free it, and do not keep it across the next status call on
/// the same thread.
#[no_mangle]
pub extern "C" fn zk_hardware_status(system: *mut c_void) -> *const c_char {
    set_status_text(hardware_status_text(system))
}

#[no_mangle]
pub extern "C" fn zk_screen_width(which: u32) -> u32 {
    if which == 0 {
        400
    } else {
        320
    }
}

#[no_mangle]
pub extern "C" fn zk_screen_height(_which: u32) -> u32 {
    240
}

/// Copies RGBA8 pixels into `out`. Returns the full byte length (which may
/// exceed `capacity`; then the copy was truncated).
///
/// The call's duration is what [`zk_last_screen_read_micros`] reports. It is
/// separate from [`zk_last_frame_micros`] because reading a screen (and turning
/// it into an image on the Swift side) is presentation cost, not emulation.
#[no_mangle]
pub extern "C" fn zk_read_screen(
    system: *mut c_void,
    which: u32,
    out: *mut u8,
    capacity: usize,
) -> usize {
    if system.is_null() || out.is_null() {
        return 0;
    }
    // SAFETY: see `zk_run_frame`: serial calls guarantee exclusive access to the
    // `System` behind `system`.
    let system = unsafe { &mut *(system as *mut System) };
    let screen = if which == 0 {
        Screen::Top
    } else {
        Screen::Bottom
    };
    let started = Instant::now();
    let pixels = system.read_screen(screen);
    let n = pixels.len().min(capacity);
    // SAFETY: `out` is non-NULL and the caller guarantees `capacity` writable
    // bytes; `n <= capacity`. The source buffer is owned by the `System`, so it
    // cannot overlap the caller's `out` buffer.
    unsafe { ptr::copy_nonoverlapping(pixels.as_ptr(), out, n) };
    perf::record_screen_read(which, started.elapsed());
    pixels.len()
}

/// Microseconds the last [`zk_read_screen`] call took for `which` (0 = top,
/// other = bottom), 0 before the first read.
#[no_mangle]
pub extern "C" fn zk_last_screen_read_micros(which: u32) -> u64 {
    perf::last_screen_read_micros(which)
}

/// Copies interleaved stereo i16 samples into `out`. Returns frames written.
///
/// The call's duration is what [`zk_last_audio_take_micros`] reports.
#[no_mangle]
pub extern "C" fn zk_take_audio(system: *mut c_void, out: *mut i16, capacity: usize) -> usize {
    if system.is_null() || out.is_null() {
        return 0;
    }
    // SAFETY: see `zk_run_frame`: serial calls guarantee exclusive access to the
    // `System` behind `system`.
    let system = unsafe { &mut *(system as *mut System) };
    let started = Instant::now();
    let samples = system.take_audio();
    let frames = samples.len().min(capacity / 2);
    // SAFETY: `out` is non-NULL and the caller guarantees space for `capacity`
    // `i16` values. `frames <= capacity / 2`, so the largest index written,
    // `2 * frames - 1`, is smaller than `capacity`.
    for (i, [l, r]) in samples.iter().take(frames).enumerate() {
        unsafe {
            *out.add(i * 2) = *l;
            *out.add(i * 2 + 1) = *r;
        }
    }
    perf::record_audio_take(started.elapsed());
    frames
}

/// Microseconds the last [`zk_take_audio`] call took, 0 before the first call.
#[no_mangle]
pub extern "C" fn zk_last_audio_take_micros() -> u64 {
    perf::last_audio_take_micros()
}

/// Buttons use the 3DS HID bit layout (PadState). `touch` is 0/1; coordinates
/// are in bottom-screen pixels.
#[no_mangle]
pub extern "C" fn zk_set_input(
    system: *mut c_void,
    buttons: u32,
    circle_x: f32,
    circle_y: f32,
    touch: i32,
    touch_x: u16,
    touch_y: u16,
) {
    if system.is_null() {
        return;
    }
    // SAFETY: see `zk_run_frame`: serial calls guarantee exclusive access to the
    // `System` behind `system`.
    let system = unsafe { &mut *(system as *mut System) };
    let (c_stick_x, c_stick_y) = C_STICK.with(Cell::get);
    system.set_input(InputState {
        buttons: PadState::from_bits_truncate(buttons),
        circle_x,
        circle_y,
        c_stick_x,
        c_stick_y,
        touch: if touch != 0 {
            Some((touch_x, touch_y))
        } else {
            None
        },
        tilt: [0.0, 0.0],
    });
}

/// Sets the New 3DS C-stick vector that the next [`zk_set_input`] call on this
/// thread pushes.
///
/// [`zk_set_input`] predates the C-stick and has no parameter for it, so this
/// call stores the vector in a thread-local slot; the next `zk_set_input` on
/// the same thread (the runtime's serial queue, where all input calls live)
/// merges it into the input state. The value starts at (0, 0): pass (0, 0) to
/// release the stick, as the app does when the virtual nub is let go. Values
/// are clamped to -1.0 ... 1.0 and NaN becomes 0, so a broken caller cannot
/// poison the console. A NULL `system` is a no-op, like the other input calls.
///
/// Mapping, for the app side: +x is right and +y is up, the same convention as
/// the Circle Pad in `zk_set_input`. The virtual C-stick in
/// ios/app/Sources/VirtualControlsView.swift removes a 14% dead zone from the
/// drag distance before it reports, so a resting finger is exactly (0, 0).
#[no_mangle]
pub extern "C" fn zk_set_cstick(system: *mut c_void, c_stick_x: f32, c_stick_y: f32) {
    if system.is_null() {
        return;
    }
    fn sanitize(value: f32) -> f32 {
        if value.is_finite() {
            value.clamp(-1.0, 1.0)
        } else {
            0.0
        }
    }
    C_STICK.with(|slot| slot.set((sanitize(c_stick_x), sanitize(c_stick_y))));
}

// -- Software keyboard (3DS library applet) ----------------------------------

/// 1 while a title waits on the 3DS software keyboard (the library applet a game
/// starts to have a name or another text typed in), 0 when none is open or
/// `system` is NULL.
///
/// Cheap enough to call after every frame: it only checks whether the applet is
/// running. When it turns 1, read the request with
/// [`zk_keyboard_request_json`] and stop running frames until
/// [`zk_answer_keyboard`] has answered it. The title is waiting, so a running
/// frame loop would only burn CPU; the desktop frontend stops emulating while it
/// types for the same reason.
#[no_mangle]
pub extern "C" fn zk_keyboard_pending(system: *mut c_void) -> i32 {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`, read
    // on the caller's serial queue like every other call that takes a handle.
    let pending = (unsafe { (system as *mut System).as_ref() })
        .is_some_and(|system| system.keyboard_request().is_some());
    i32::from(pending)
}

/// The pending software-keyboard request as one JSON document, or NULL when no
/// request is open (or `system` is NULL).
///
/// Schema 1:
///
/// ```json
/// {"schema":1,"hint":"Your name","text":"Link","maxLength":8,
///  "buttons":["Cancel","OK"],"valid":"notEmptyNotBlank"}
/// ```
///
/// `hint` is the applet's prompt line, `text` the initial text (possibly cut to
/// keep the document within `ZK_KEYBOARD_JSON_MAX_BYTES`), `maxLength` the
/// title's limit in UTF-16 units, `buttons` the labels left to right (the last
/// one confirms) and `valid` the confirming button's rule: `anything`,
/// `notEmpty`, `notEmptyNotBlank`, `notBlank` or `fixedLength` (exactly
/// `maxLength` units).
///
/// The pointer is owned by this library and remains valid until the next
/// [`zk_keyboard_request_json`] call **on the same thread**; copy the text
/// (for example `String(cString:)` in Swift), do not free it, and do not keep
/// it across another call. Call it on the runtime's serial queue, like every
/// call that takes a handle.
#[no_mangle]
pub extern "C" fn zk_keyboard_request_json(system: *mut c_void) -> *const c_char {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`; only
    // read here, on the caller's serial queue.
    let request = (unsafe { (system as *mut System).as_ref() })
        .and_then(System::keyboard_request);
    match request {
        Some(request) => set_keyboard_json(keyboard_request_json(request)),
        None => {
            // Clear the thread's old document so a stale pointer cannot report a
            // request that has already been answered.
            let _ = KEYBOARD_JSON.try_with(|slot| *slot.borrow_mut() = CString::default());
            ptr::null()
        }
    }
}

/// Answers the pending software-keyboard request with `text` (UTF-8) and the
/// `button` pressed, zero being the leftmost and the last one confirming.
///
/// 0 = answered (the title wakes up on its next frame), -1 = NULL/invalid
/// handle, -2 = NULL or non-UTF-8 text, -3 = no request is open (already
/// answered or the title closed it). The text is truncated to the request's
/// `maxLength` and to the shared block the title reads it from, like the
/// console does; a button index past the last button counts as the last one.
///
/// Call it on the runtime's serial queue. After a 0, resume the frame loop: the
/// title continues from the frame it was waiting in.
#[no_mangle]
pub extern "C" fn zk_answer_keyboard(system: *mut c_void, text: *const c_char, button: u32) -> i32 {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`, used
    // exclusively here on the serial queue that owns it.
    let Some(system) = (unsafe { (system as *mut System).as_mut() }) else {
        return -1;
    };
    let Some(text) = read_c_string(text) else {
        return -2;
    };
    if system.keyboard_request().is_none() {
        return -3;
    }
    system.answer_keyboard(&text, button as usize);
    0
}

/// Releases a handle returned by `zk_create()`. Safe to call with NULL.
///
/// Also releases a saved state the handle had measured and not copied yet (see
/// [`savestate::zk_save_state_discard`]), so an abandoned save does not outlive
/// the runtime.
#[no_mangle]
pub extern "C" fn zk_destroy(system: *mut c_void) {
    if !system.is_null() {
        // The handle's measured saved state is owned by this library, not by the
        // `System`; release it before the pointer can be handed to a new system.
        savestate::forget(system);
        // Drop the DLC report kept for this handle, so a freed address can not
        // answer for a later system.
        dlc::forget_report(system as usize);
        // SAFETY: `system` is a pointer produced by `zk_create` (a `Box<System>`
        // leaked through `Box::into_raw`) and is freed exactly once here. The C
        // ABI requires the caller to stop using the handle afterwards.
        unsafe { drop(Box::from_raw(system as *mut System)) };
    }
}

#[cfg(test)]
mod tests {
    use std::ffi::{c_char, c_void, CStr};
    use std::ptr;
    use std::sync::atomic::Ordering;
    use std::sync::{Mutex, MutexGuard};

    #[cfg(feature = "linked")]
    use zakuro_core::{Config, System};

    use super::{
        clear_last_error, dlc, keyboard_request_json, render_scale, set_last_error,
        store_render_scale, zk_answer_keyboard, zk_create, zk_destroy, zk_dlc_status,
        zk_hardware_status, zk_keyboard_pending, zk_keyboard_request_json,
        zk_last_audio_take_micros, zk_last_error,
        zk_last_frame_gpu_busy_micros, zk_last_frame_micros, zk_last_screen_read_micros,
        zk_linked_code, zk_linked_program_id, zk_profiler_hot_spots, zk_profiler_start,
        zk_recompiled, zk_recompiled_status, zk_set_dlc_paths, zk_set_hardware_option,
        zk_apply_render_scale, zk_set_hardware_renderer, zk_set_render_scale, zk_set_texture_packs,
        zk_set_vulkan_library, texture_packs_enabled, DEFAULT_RENDER_SCALE,
        KEYBOARD_JSON_MAX_BYTES, MAX_RENDER_SCALE, MIN_RENDER_SCALE, RENDER_SCALE,
    };
    #[cfg(feature = "linked")]
    use super::{clear_linked_refusal, set_linked_refusal};
    #[cfg(not(feature = "linked"))]
    use zakuro_core::{Config, System};
    use zakuro_core::services::keyboard::{Request as KeyboardRequest, Valid as KeyboardValid};

    /// Copies the current thread's last error, if any.
    fn last_error_text() -> Option<String> {
        let pointer = zk_last_error();
        if pointer.is_null() {
            return None;
        }
        // SAFETY: the pointer comes from `zk_last_error` and stays valid until
        // the next `zk_create` / `zk_last_error` call on this thread; it is read
        // immediately here.
        Some(
            unsafe { CStr::from_ptr(pointer) }
                .to_string_lossy()
                .into_owned(),
        )
    }

    /// Copies the text `zk_recompiled_status` just wrote for `system`.
    fn status_text(system: *mut c_void) -> String {
        let pointer = zk_recompiled_status(system);
        assert!(!pointer.is_null(), "status text is never NULL");
        // SAFETY: pointer owned by the library and valid until the next status
        // call on this thread; read immediately.
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }

    /// Copies the text `zk_profiler_hot_spots` just wrote for `system`.
    fn hot_spots_text(system: *mut c_void, count: u32) -> String {
        let pointer = zk_profiler_hot_spots(system, count);
        assert!(!pointer.is_null(), "hot spots text is never NULL");
        // SAFETY: as in `status_text`.
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }

    /// Copies the text `zk_hardware_status` just wrote for `system`.
    fn hardware_status(system: *mut c_void) -> String {
        let pointer = zk_hardware_status(system);
        assert!(!pointer.is_null(), "hardware status text is never NULL");
        // SAFETY: as in `status_text`.
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }

    #[test]
    fn no_error_by_default() {
        clear_last_error();
        assert!(zk_last_error().is_null());
        assert_eq!(last_error_text(), None);
    }

    #[test]
    fn error_round_trips() {
        set_last_error("boom");
        assert_eq!(last_error_text().as_deref(), Some("boom"));
        clear_last_error();
        assert!(zk_last_error().is_null());
    }

    #[test]
    fn interior_nul_is_escaped() {
        set_last_error("bad\0message");
        assert_eq!(last_error_text().as_deref(), Some("bad\\0message"));
    }

    #[test]
    fn null_rom_is_reported() {
        clear_last_error();
        let system = zk_create(ptr::null(), ptr::null());
        assert!(system.is_null());
        let message = last_error_text().expect("null rom must set an error");
        assert!(
            message.contains("rom path is NULL"),
            "unexpected: {message}"
        );
    }

    #[test]
    fn non_utf8_rom_path_is_reported() {
        clear_last_error();
        let rom = b"bad\xFFpath\0";
        // SAFETY: `rom` is a NUL-terminated buffer that outlives this call.
        let system = zk_create(rom.as_ptr() as *const c_char, ptr::null());
        assert!(system.is_null());
        let message = last_error_text().expect("invalid UTF-8 must set an error");
        assert!(message.contains("not valid UTF-8"), "unexpected: {message}");
    }

    #[test]
    fn error_state_is_per_thread() {
        set_last_error("main thread");
        let worker = std::thread::spawn(|| {
            // A fresh thread starts without an error, then keeps its own message.
            assert!(zk_last_error().is_null());
            set_last_error("worker thread");
            last_error_text()
        })
        .join()
        .expect("worker thread must not panic");
        assert_eq!(worker.as_deref(), Some("worker thread"));
        // The worker's write did not clobber this thread's message.
        assert_eq!(last_error_text().as_deref(), Some("main thread"));
    }

    #[test]
    fn null_handle_reports_no_recompiled_code() {
        assert_eq!(zk_recompiled(ptr::null_mut()), 0);
    }

    #[test]
    fn missing_rom_is_reported() {
        // A syntactically valid path exercises the full create path up to the
        // loader (logger install, frame-time reset) and its failure report.
        clear_last_error();
        let path = std::ffi::CString::new("this-rom-does-not-exist.3ds").expect("no NUL");
        let system = zk_create(path.as_ptr(), ptr::null());
        assert!(system.is_null());
        let message = last_error_text().expect("a failed load must set an error");
        assert!(message.contains("failed to load"), "unexpected: {message}");
    }

    #[test]
    fn linked_build_reports_its_knobs() {
        #[cfg(feature = "linked")]
        {
            assert_eq!(zk_linked_code(), 1);
            let id = zk_linked_program_id();
            assert_ne!(id, 0, "the linked feature needs ZAKURO_LINKED_PROGRAM_ID");
            assert_eq!(super::linked::program_id(), Some(id));
            let tables = super::linked::describe_tables().expect("placeholder tables");
            assert!(
                tables.contains(&format!("{id:016X}")),
                "unexpected: {tables}"
            );
            assert!(tables.contains("interface ABI 5"), "unexpected: {tables}");
            let code = super::linked::code().expect("tables for the build-time title ID");
            // The stand-in tables carry a layout-compatible interface version, so
            // Zakuro turns them into a Library; they hold no code.
            let library = zakuro_core::recompiled::Library::linked(&code)
                .expect("accepted interface version");
            assert_eq!(library.describe(), "0 entry points, 0 modules");
        }
        #[cfg(not(feature = "linked"))]
        {
            assert_eq!(zk_linked_code(), 0);
            assert_eq!(zk_linked_program_id(), 0);
        }
    }

    #[cfg(feature = "linked")]
    #[test]
    fn linked_abi_mismatch_is_refused() {
        use zakuro_core::recompiled::{Library, Linked};

        // Interface version 3 is older than the oldest one Zakuro accepts, so a
        // `Linked` built for it is refused and the loader interprets instead.
        // SAFETY: the pointers are never read; the version is checked first.
        let old = unsafe { Linked::new(0, 3, ptr::null(), 0, ptr::null(), 0) };
        let error = match Library::linked(&old) {
            Ok(_) => panic!("interface version 3 must be refused"),
            Err(error) => error,
        };
        assert!(error.contains("version"), "unexpected: {error}");
    }

    #[test]
    fn timers_start_at_zero() {
        // No frame has run on this test's account, so nothing to report yet.
        // Other tests never call the frame entry points (there is no ROM).
        assert_eq!(zk_last_frame_micros(), 0);
        assert_eq!(zk_last_frame_gpu_busy_micros(), 0);
        assert_eq!(zk_last_screen_read_micros(0), 0);
        assert_eq!(zk_last_screen_read_micros(1), 0);
        assert_eq!(zk_last_audio_take_micros(), 0);
    }

    #[test]
    fn null_handle_status_is_readable() {
        let text = status_text(ptr::null_mut());
        assert!(text.contains("no system"), "unexpected: {text}");
    }

    #[test]
    fn hardware_switch_round_trips() {
        // The build default (AUTO) is whatever `ZAKURO_IOS_HARDWARE` said at
        // compile time; a run-time call pins it either way for the next load.
        assert_eq!(zk_set_hardware_renderer(1), 0);
        assert!(super::hardware_requested());
        assert_eq!(zk_set_hardware_renderer(0), 0);
        assert!(!super::hardware_requested());
        // Leave the build default for the other tests, which need no device.
        super::HARDWARE_SETTING.store(super::HARDWARE_AUTO, std::sync::atomic::Ordering::Relaxed);
    }

    #[test]
    fn hardware_status_without_a_system_is_readable() {
        let text = hardware_status(ptr::null_mut());
        assert!(text.contains("no system"), "unexpected: {text}");
    }

    #[test]
    fn apply_render_scale_rejects_invalid_arguments_without_touching_a_system() {
        assert_eq!(zk_apply_render_scale(ptr::null_mut(), 2), -1);
        for scale in [0u32, MAX_RENDER_SCALE + 1, 100, u32::MAX] {
            assert_eq!(zk_apply_render_scale(ptr::null_mut(), scale), -1);
        }
    }

    /// The cheapest proof that `ash` can make a Vulkan device at all on the
    /// build that ships to the device: run it on a machine with Vulkan or
    /// MoltenVK installed, before an IPA, with
    /// `cargo test -p zakuro-ios --lib -- --ignored hardware_probe_makes_a_device`.
    /// A machine without Vulkan fails it by design, which is why it is ignored.
    #[test]
    #[ignore = "needs Vulkan/MoltenVK on the host"]
    fn hardware_probe_makes_a_device() {
        assert_eq!(
            super::zk_hardware_probe(),
            0,
            "{}",
            last_error_text().unwrap_or_default()
        );
    }

    #[test]
    fn hardware_options_are_a_whitelist() {
        // A known switch takes a value, then unsets it again with NULL.
        assert_eq!(
            zk_set_hardware_option(c"gpu_shaders".as_ptr(), c"1".as_ptr()),
            0
        );
        assert_eq!(std::env::var("ZAKURO_GPU_SHADERS").as_deref(), Ok("1"));
        assert_eq!(
            zk_set_hardware_option(c"gpu_shaders".as_ptr(), ptr::null()),
            0
        );
        assert!(std::env::var_os("ZAKURO_GPU_SHADERS").is_none());

        // Unknown or missing names are errors, not silent no-ops.
        clear_last_error();
        assert_eq!(
            zk_set_hardware_option(c"no_such_option".as_ptr(), ptr::null()),
            -1
        );
        let message = last_error_text().expect("an unknown option must set an error");
        assert!(message.contains("unknown option"), "unexpected: {message}");
        assert_eq!(zk_set_hardware_option(ptr::null(), ptr::null()), -1);
    }

    #[test]
    fn vulkan_library_requires_a_path() {
        clear_last_error();
        assert_eq!(zk_set_vulkan_library(ptr::null()), -1);
        let message = last_error_text().expect("a NULL path must set an error");
        assert!(message.contains("path is NULL"), "unexpected: {message}");
    }

    #[test]
    fn profiler_ffi_needs_a_handle() {
        assert_eq!(zk_profiler_start(ptr::null_mut()), -1);
        // A NULL handle has no samples, and the formatter must not invent any.
        assert_eq!(hot_spots_text(ptr::null_mut(), 3), "");
    }

    /// A `System` with no ROM, enough to exercise the status/diagnostic handle
    /// paths without emulation. The placeholder linked tables stand in for the
    /// generated archive, which only a real build links.
    #[cfg(feature = "linked")]
    fn placeholder_system() -> Box<System> {
        let mut system = Box::new(System::new(Config::default()));
        system.config.linked =
            Some(super::linked::code().expect("placeholder tables and build-time title ID"));
        system
    }

    #[cfg(feature = "linked")]
    fn handle_of(system: &mut System) -> *mut c_void {
        system as *mut System as *mut c_void
    }

    #[cfg(feature = "linked")]
    #[test]
    fn linked_status_distinguishes_interpreter_and_aot() {
        use zakuro_core::recompiled::Library;

        let mut system = placeholder_system();
        let handle = handle_of(&mut system);
        // `Config.linked` set but no library accepted yet: the loader would
        // interpret everything, and the status names the linked title.
        assert_eq!(zk_recompiled(handle), 0);
        let text = status_text(handle);
        assert!(text.contains("interpreting"), "unexpected: {text}");
        assert!(
            text.contains(&format!("{:016X}", zk_linked_program_id())),
            "unexpected: {text}"
        );

        // What the loader does on acceptance: the same handle reports AOT, and
        // the placeholder tables are described as empty, not invented.
        let code = system.config.linked.expect("placeholder tables");
        system.recompiled = Some(
            Library::linked(&code).expect("placeholder tables carry a usable interface version"),
        );
        assert_eq!(zk_recompiled(handle), 1);
        let text = status_text(handle);
        assert!(text.contains("AOT active"), "unexpected: {text}");
        assert!(
            text.contains("0 entry points, 0 modules"),
            "unexpected: {text}"
        );
    }

    #[cfg(feature = "linked")]
    #[test]
    fn linked_refusal_reason_reaches_status() {
        let mut system = placeholder_system();
        let handle = handle_of(&mut system);
        set_linked_refusal("it was built for version 3 of the interface, this is 5");
        let text = status_text(handle);
        clear_linked_refusal();
        assert!(text.contains("version 3"), "unexpected: {text}");
    }

    /// Serializes the tests that change the process-wide render scale: the test
    /// harness runs them in parallel, and the scale is one atomic for the whole
    /// process.
    static RENDER_SCALE_TEST_LOCK: Mutex<()> = Mutex::new(());

    /// Puts the render scale back to its default when a test ends, including
    /// while a failing test unwinds, so every section starts from 1x.
    struct RenderScaleReset;

    impl Drop for RenderScaleReset {
        fn drop(&mut self) {
            RENDER_SCALE.store(DEFAULT_RENDER_SCALE, Ordering::Relaxed);
        }
    }

    /// The render-scale tests' serial section, with the default restored on exit.
    fn render_scale_test_section() -> (MutexGuard<'static, ()>, RenderScaleReset) {
        let guard = RENDER_SCALE_TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        (guard, RenderScaleReset)
    }

    #[test]
    fn render_scale_defaults_to_one() {
        let (_section, _reset) = render_scale_test_section();
        assert_eq!(DEFAULT_RENDER_SCALE, 1);
        assert_eq!(RENDER_SCALE.load(Ordering::Relaxed), 1);
        assert_eq!(render_scale(), 1);
    }

    #[test]
    fn render_scale_accepts_one_to_ten() {
        let (_section, _reset) = render_scale_test_section();
        for scale in MIN_RENDER_SCALE..=MAX_RENDER_SCALE {
            assert_eq!(
                zk_set_render_scale(scale),
                0,
                "scale {scale} must be accepted"
            );
            assert_eq!(render_scale(), scale);
            assert!(store_render_scale(scale));
        }
    }

    #[test]
    fn render_scale_rejects_values_outside_one_to_ten() {
        let (_section, _reset) = render_scale_test_section();
        assert_eq!(zk_set_render_scale(2), 0);
        for scale in [0u32, MAX_RENDER_SCALE + 1, 100, u32::MAX] {
            clear_last_error();
            assert_eq!(
                zk_set_render_scale(scale),
                -1,
                "scale {scale} must be refused"
            );
            let message = last_error_text().expect("a refused scale must set an error");
            assert!(message.contains("outside 1..=10"), "unexpected: {message}");
            assert_eq!(
                render_scale(),
                2,
                "a refused scale must not replace the stored one"
            );
        }
    }

    #[test]
    fn render_scale_reading_clamps_a_corrupt_setting() {
        let (_section, _reset) = render_scale_test_section();
        RENDER_SCALE.store(0, Ordering::Relaxed);
        assert_eq!(render_scale(), MIN_RENDER_SCALE);
        RENDER_SCALE.store(MAX_RENDER_SCALE + 1, Ordering::Relaxed);
        assert_eq!(render_scale(), MAX_RENDER_SCALE);
    }

    // -- Software keyboard JSON and C ABI -------------------------------------

    /// A request with every field set, as the overlay would receive it.
    fn keyboard_request_fixture() -> KeyboardRequest {
        KeyboardRequest {
            hint: "Your name".to_owned(),
            text: "Link".to_owned(),
            max_length: 8,
            buttons: vec!["Cancel".to_owned(), "OK".to_owned()],
            valid: KeyboardValid::NotEmptyNotBlank,
        }
    }

    #[test]
    fn keyboard_json_carries_every_field() {
        let json = keyboard_request_json(&keyboard_request_fixture());
        assert!(json.starts_with("{\"schema\":1,"), "unexpected: {json}");
        assert!(json.contains("\"hint\":\"Your name\""), "unexpected: {json}");
        assert!(json.contains("\"text\":\"Link\""), "unexpected: {json}");
        assert!(json.contains("\"maxLength\":8"), "unexpected: {json}");
        assert!(
            json.contains("\"buttons\":[\"Cancel\",\"OK\"]"),
            "unexpected: {json}"
        );
        assert!(
            json.contains("\"valid\":\"notEmptyNotBlank\""),
            "unexpected: {json}"
        );
        assert!(json.ends_with("\"}"), "unexpected: {json}");
    }

    #[test]
    fn keyboard_json_escapes_quotes_and_control_characters() {
        let mut request = keyboard_request_fixture();
        request.hint = "a\"b\\c\n\t\u{1} Pokémon".to_owned();
        let json = keyboard_request_json(&request);
        // No raw control character may reach the C string, and the escaping is
        // the JSON one the Swift decoder expects.
        assert!(!json.chars().any(|character| character < ' '), "unexpected: {json}");
        assert!(json.contains("\"hint\":\"a\\\"b\\\\c\\n\\t\\u0001 Pokémon\""));
        assert!(json.contains("Pokémon"), "UTF-8 must survive: {json}");
    }

    #[test]
    fn keyboard_json_caps_a_huge_initial_text() {
        let mut request = keyboard_request_fixture();
        request.text = "字".repeat(20_000);
        let json = keyboard_request_json(&request);
        assert!(
            json.len() <= KEYBOARD_JSON_MAX_BYTES,
            "the document must stay bounded: {}",
            json.len()
        );
        assert!(json.contains("\"text\":\""), "unexpected: {json}");
        assert!(json.contains("\"maxLength\":"), "the fields after the text must be written");
        assert!(
            json.matches('字').count() < 20_000,
            "the initial text must be cut, not dropped or duplicated"
        );
    }

    #[test]
    fn keyboard_json_without_buttons_stays_valid() {
        let request = KeyboardRequest {
            hint: String::new(),
            text: String::new(),
            max_length: 0,
            buttons: Vec::new(),
            valid: KeyboardValid::Anything,
        };
        let json = keyboard_request_json(&request);
        assert!(json.contains("\"buttons\":[]"), "unexpected: {json}");
        assert!(json.contains("\"valid\":\"anything\""), "unexpected: {json}");
    }

    #[test]
    fn keyboard_ffi_names_the_same_rules_as_the_applet() {
        for (valid, name) in [
            (KeyboardValid::Anything, "anything"),
            (KeyboardValid::NotEmpty, "notEmpty"),
            (KeyboardValid::NotEmptyNotBlank, "notEmptyNotBlank"),
            (KeyboardValid::NotBlank, "notBlank"),
            (KeyboardValid::FixedLength, "fixedLength"),
        ] {
            let mut request = keyboard_request_fixture();
            request.valid = valid;
            assert!(
                keyboard_request_json(&request).contains(&format!("\"valid\":\"{name}\"")),
                "the app has to map {name} back to the same rule"
            );
        }
    }

    /// A minimal applet configuration laid out the way the SDK lays it out: two
    /// buttons with their default labels, "Name" as the hint, a 16-unit limit
    /// and the not-empty/not-blank rule.
    fn keyboard_config() -> Vec<u8> {
        let mut config = vec![0u8; 0x14C];
        config[0x04] = 1; // two buttons: Cancel, OK
        config[0x08] = 2; // NotEmptyNotBlank
        config[0x20..0x22].copy_from_slice(&16u16.to_le_bytes()); // max length
        for (index, unit) in "Name".encode_utf16().enumerate() {
            let at = 0x90 + index * 2;
            config[at..at + 2].copy_from_slice(&unit.to_le_bytes());
        }
        config
    }

    #[test]
    fn keyboard_ffi_round_trips_a_request() {
        let mut system = Box::new(System::new(Config::default()));
        let handle = (&mut *system) as *mut System as *mut c_void;

        // No request yet: pending 0, no document, and answering is "no request".
        assert_eq!(zk_keyboard_pending(handle), 0);
        assert!(zk_keyboard_request_json(handle).is_null());
        assert_eq!(zk_answer_keyboard(handle, c"unused".as_ptr(), 0), -3);

        zakuro_core::services::keyboard::start(&mut system, keyboard_config(), None);
        assert_eq!(zk_keyboard_pending(handle), 1);
        let pointer = zk_keyboard_request_json(handle);
        assert!(!pointer.is_null(), "a pending request must have a document");
        // SAFETY: the pointer is library-owned and valid until the next keyboard
        // document call on this thread; it is copied immediately.
        let json = unsafe { CStr::from_ptr(pointer) }
            .to_str()
            .expect("the JSON is UTF-8")
            .to_owned();
        assert!(json.contains("\"hint\":\"Name\""), "unexpected: {json}");
        assert!(json.contains("\"text\":\"\""), "unexpected: {json}");
        assert!(json.contains("\"maxLength\":16"), "unexpected: {json}");
        assert!(
            json.contains("\"buttons\":[\"Cancel\",\"OK\"]"),
            "unexpected: {json}"
        );
        assert!(
            json.contains("\"valid\":\"notEmptyNotBlank\""),
            "unexpected: {json}"
        );

        // Answering closes the request, moves the frame loop back to work, and a
        // second answer is refused instead of double-closing the applet.
        assert_eq!(zk_answer_keyboard(handle, c"Link".as_ptr(), 1), 0);
        assert_eq!(zk_keyboard_pending(handle), 0);
        assert!(zk_keyboard_request_json(handle).is_null());
        assert_eq!(zk_answer_keyboard(handle, c"Link".as_ptr(), 1), -3);
        // Answering needs a real text pointer; NULL is a bad argument, not a
        // close.
        assert_eq!(zk_answer_keyboard(handle, ptr::null(), 0), -2);
    }

    #[test]
    fn keyboard_ffi_rejects_a_bad_handle() {
        assert_eq!(zk_keyboard_pending(ptr::null_mut()), 0);
        assert!(zk_keyboard_request_json(ptr::null_mut()).is_null());
        assert_eq!(zk_answer_keyboard(ptr::null_mut(), c"x".as_ptr(), 0), -1);
    }

    /// Texture packs start on, like upstream, and the FFI switch applies to the
    /// next load; no pack in place means the loader reads nothing either way.
    #[test]
    fn texture_packs_default_on_and_switch_for_the_next_load() {
        assert!(texture_packs_enabled(), "texture packs default to on");
        assert_eq!(zk_set_texture_packs(0), 0);
        assert!(!texture_packs_enabled());
        assert_eq!(zk_set_texture_packs(1), 0);
        assert!(texture_packs_enabled());
    }

    // -- Downloadable content (DLC) ------------------------------------------

    /// The synthetic DLC integration tests' game title id; no real game has it.
    const DLC_TEST_GAME: u64 = 0x0004_0000_0FF3_DE21;
    /// The fixture game's DLC title id: the same low half, the DLC high half.
    const DLC_TEST_DLC: u64 = 0x0004_008C_0FF3_DE21;

    /// Calls `zk_set_dlc_paths` with these paths, keeping their strings alive
    /// for the call. An empty slice clears the setting.
    fn set_dlc_paths(paths: &[std::path::PathBuf]) -> i32 {
        let owned: Vec<std::ffi::CString> = paths
            .iter()
            .map(|path| {
                std::ffi::CString::new(path.to_string_lossy().as_bytes())
                    .expect("test paths have no NUL")
            })
            .collect();
        let pointers: Vec<*const c_char> = owned.iter().map(|path| path.as_ptr()).collect();
        let (array, count) = if pointers.is_empty() {
            (ptr::null(), 0)
        } else {
            (pointers.as_ptr(), pointers.len() as u32)
        };
        zk_set_dlc_paths(array, count)
    }

    /// Copies the text `zk_dlc_status` just wrote for `system`.
    fn dlc_status(system: *mut c_void) -> String {
        let pointer = zk_dlc_status(system);
        assert!(!pointer.is_null(), "DLC status text is never NULL");
        // SAFETY: pointer owned by the library and valid until the next status
        // call on this thread; read immediately.
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }

    /// A synthetic decrypted base game (CXI) of the DLC fixture title.
    fn synthetic_game_rom() -> std::path::PathBuf {
        zakuro_fs::testing::write(
            "dlc-create",
            "game.cxi",
            &zakuro_fs::testing::ncch(DLC_TEST_GAME, Some(&[1; 8]), &[]),
        )
    }

    /// A synthetic decrypted DLC CIA of `title` holding one content with a RomFS.
    fn synthetic_dlc(title: u64, name: &str) -> std::path::PathBuf {
        let content = zakuro_fs::testing::ncch(title, None, &[("d.bin", b"y")]);
        let data = zakuro_fs::testing::cia(title, 0x0410, &[(0, Some(content.as_slice()))]);
        zakuro_fs::testing::write("dlc-create", name, &data)
    }

    /// `zk_set_dlc_paths` refuses bad arguments, leaves the setting unchanged on
    /// failure and clears it with NULL/0.
    #[test]
    fn dlc_paths_arguments_are_checked() {
        let _guard = dlc::test_lock();

        // A NULL array with a non-zero count is an argument error, not a clear.
        clear_last_error();
        assert_eq!(zk_set_dlc_paths(ptr::null(), 1), -1);
        assert!(last_error_text()
            .unwrap_or_default()
            .contains("path array is NULL"));

        // A non-UTF-8 path is refused and the previous setting is kept.
        let before = dlc::pending_paths();
        let bad = b"bad\xFFpath\0";
        let pointers = [bad.as_ptr() as *const c_char];
        clear_last_error();
        assert_eq!(zk_set_dlc_paths(pointers.as_ptr(), 1), -1);
        assert!(last_error_text()
            .unwrap_or_default()
            .contains("not valid UTF-8"));
        assert_eq!(
            dlc::pending_paths(),
            before,
            "a failed call leaves the setting unchanged"
        );

        // A NULL element and an empty path are refused too.
        let pointers = [ptr::null()];
        clear_last_error();
        assert_eq!(zk_set_dlc_paths(pointers.as_ptr(), 1), -1);
        assert!(last_error_text()
            .unwrap_or_default()
            .contains("NULL or not valid UTF-8"));
        let empty = b"\0";
        let pointers = [empty.as_ptr() as *const c_char];
        clear_last_error();
        assert_eq!(zk_set_dlc_paths(pointers.as_ptr(), 1), -1);
        assert!(last_error_text().unwrap_or_default().contains("empty"));

        // More files than a title may attach is an argument error as well.
        let path = std::ffi::CString::new("/tmp/too-many.cia").expect("no NUL");
        let pointers = vec![path.as_ptr(); dlc::MAX_DLC_FILES + 1];
        clear_last_error();
        assert_eq!(
            zk_set_dlc_paths(pointers.as_ptr(), pointers.len() as u32),
            -1
        );
        assert!(last_error_text().unwrap_or_default().contains("more than"));

        // NULL and a zero count both clear the setting.
        assert_eq!(zk_set_dlc_paths(ptr::null(), 0), 0);
        assert!(dlc::pending_paths().is_empty());
        assert_eq!(set_dlc_paths(&[]), 0);
        assert!(dlc::pending_paths().is_empty());
    }

    /// The setter stores the paths for the next load, in order, until replaced.
    #[test]
    fn dlc_paths_are_stored_for_the_next_load() {
        let _guard = dlc::test_lock();
        let paths = [
            std::path::PathBuf::from("/tmp/one.cia"),
            std::path::PathBuf::from("/tmp/two.cia"),
        ];
        assert_eq!(set_dlc_paths(&paths), 0);
        assert_eq!(dlc::pending_paths(), paths);
        assert_eq!(set_dlc_paths(&[]), 0);
        assert!(dlc::pending_paths().is_empty());
    }

    /// `zk_dlc_status` answers for a handle, and a NULL handle gets a readable line.
    #[test]
    fn dlc_status_needs_a_system() {
        let text = dlc_status(ptr::null_mut());
        assert!(text.contains("no system"), "unexpected: {text}");
    }

    /// A valid decrypted DLC of the game is attached by the next zk_create, and
    /// the status reports its title, version and contents.
    #[test]
    fn a_valid_dlc_attaches_to_the_synthetic_game() {
        let _guard = dlc::test_lock();
        let game = synthetic_game_rom();
        let dlc_path = synthetic_dlc(DLC_TEST_DLC, "valid.cia");
        assert_eq!(set_dlc_paths(&[dlc_path.clone()]), 0);
        let game_path = std::ffi::CString::new(game.to_string_lossy().as_bytes()).expect("no NUL");

        let system = zk_create(game_path.as_ptr(), ptr::null());
        assert!(!system.is_null(), "a synthetic game with a valid DLC must load");
        // SAFETY: a live handle from zk_create, read on this (test) thread
        // before it is destroyed.
        let loaded = unsafe { &*(system as *const System) };
        assert_eq!(
            loaded
                .dlc
                .iter()
                .map(|dlc| dlc.title_id)
                .collect::<Vec<_>>(),
            vec![DLC_TEST_DLC]
        );
        let status = dlc_status(system);
        assert!(status.contains("1 DLC attached"), "unexpected: {status}");
        assert!(status.contains("0004008C0FF3DE21"), "unexpected: {status}");
        assert!(status.contains("v1.1.0"), "unexpected: {status}");
        assert!(status.contains("indexes [0]"), "unexpected: {status}");
        assert!(!status.contains("left out"), "unexpected: {status}");

        zk_destroy(system);
        assert_eq!(set_dlc_paths(&[]), 0);
        std::fs::remove_file(game).unwrap();
        std::fs::remove_file(dlc_path).unwrap();
    }

    /// A refused DLC does not fail the load: the base game runs without it and
    /// the status says which file was left out and why.
    #[test]
    fn a_refused_dlc_does_not_fail_the_load() {
        let _guard = dlc::test_lock();
        let game = synthetic_game_rom();
        // DLC of another game: same high half, a different low half.
        let other = 0x0004_008C_0FF3_DE22u64;
        let dlc_path = synthetic_dlc(other, "other-game.cia");
        assert_eq!(set_dlc_paths(&[dlc_path.clone()]), 0);
        let game_path = std::ffi::CString::new(game.to_string_lossy().as_bytes()).expect("no NUL");

        let system = zk_create(game_path.as_ptr(), ptr::null());
        assert!(!system.is_null(), "the base game must load without the refused DLC");
        // SAFETY: a live handle from zk_create, read before it is destroyed.
        let loaded = unsafe { &*(system as *const System) };
        assert!(loaded.dlc.is_empty(), "a refused DLC must not attach");
        let status = dlc_status(system);
        assert!(status.contains("no DLC attached"), "unexpected: {status}");
        assert!(status.contains("left out"), "unexpected: {status}");
        assert!(status.contains("low half"), "unexpected: {status}");

        zk_destroy(system);
        // The report goes with the handle.
        assert!(dlc::report_for(system as usize).is_none());
        assert_eq!(set_dlc_paths(&[]), 0);
        std::fs::remove_file(game).unwrap();
        std::fs::remove_file(dlc_path).unwrap();
    }
}

