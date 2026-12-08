//! Presentation of the 3DS screens on the host's Metal layer (A1).
//!
//! The app owns a `UIView` whose backing layer is a `CAMetalLayer` and hands
//! its pointer to [`zk_presenter_create`]. Zakuro's Vulkan presenter wraps that
//! layer in a surface and a swapchain (through `ash-window`'s UIKit support,
//! which calls `vkCreateMetalSurfaceEXT`), and [`zk_create_presented`] loads a
//! ROM on the Vulkan device that the presenter and the renderer share. Every
//! frame the app calls [`zk_present`] with the handle returned by
//! [`zk_create_presented`]; the screens the renderer drew are then shown
//! straight from the GPU instead of being copied to the CPU.
//!
//! This is optional and one of several presentation paths:
//!
//! | path | what the app does |
//! |---|---|
//! | A1, shared device | `zk_create_presented` + `zk_present`: the renderer's images go to the swapchain, no readback |
//! | A1, renderer on the CPU | same calls, but `zk_present` uploads `zk_read_screen`-equivalent pixels through the swapchain |
//! | A0 / software | plain `zk_create` + `zk_read_screen` + `CGImage` (no presenter at all) |
//!
//! On iOS the Vulkan implementation is MoltenVK over Metal. Without a loadable
//! MoltenVK the presenter cannot be made: [`zk_presenter_create`] returns
//! `NULL` with the reason in [`zk_last_error`], and the app keeps the readback
//! path. A presented system whose renderer fell back to software still
//! presents (the "renderer on the CPU" row): that removes the CGImage step and
//! keeps a real Metal layer for the system Metal HUD, though the pixels still
//! travel through the CPU.
//!
//! The screens can be arranged and rotated (`ScreenLayout`, `ScreenOrientation`)
//! and the app sets that through [`zk_presenter_set_layout`] and
//! [`zk_presenter_set_orientation`], so the console layout is not fixed to the
//! stacked portrait arrangement: side by side, a single screen and the console
//! arrangement turned a quarter turn all present through the same swapchain.
//! [`zk_present_layout_size`] reports the pixels the chosen arrangement takes at
//! its native size, which is the drawable size the app should give the layer;
//! [`zk_present_touch_map`] applies the same layout when mapping a touch. A
//! custom layout instead lets the app give both screens' places itself
//! ([`zk_presenter_set_custom_viewports`]), turns each screen's picture inside
//! its place ([`zk_presenter_set_custom_rotation`]) and maps touches with
//! [`zk_present_custom_touch_map`]. [`zk_presenter_set_screen_swap`] trades the
//! two screens' pictures in every layout, and both touch maps take its flag so a
//! touch follows the picture that is drawn.
//!
//! Threading follows the rest of the C ABI: a presenter is not thread-safe.
//! Create, resize and destroy it on the app's main queue (the `UIView` is a
//! UIKit object), and call [`zk_present`] on the same serial queue as
//! `zk_run_frame`. The presenter must outlive every presented system that uses
//! its device; release the systems first. A live layout/orientation change is a
//! presenter call like the others: it has to run on the serial queue too, so it
//! cannot land in the middle of a present.

use std::ffi::c_void;
use std::ptr::{self, NonNull};
use std::sync::Arc;

use raw_window_handle::{
    DisplayHandle, HandleError, HasDisplayHandle, HasWindowHandle, RawWindowHandle,
    UiKitWindowHandle, WindowHandle,
};
use zakuro_common::Screen;
use zakuro_core::System;
use zakuro_gpu::backend::vulkan::VulkanPresenter;
use zakuro_gpu::backend::TOP_WIDTH;
use zakuro_gpu::{
    layout, CustomViewports, Overlay, PresentError, Presenter, ScreenImage, ScreenLayout,
    ScreenOrientation,
};

use crate::{perf, set_last_error};

/// A `UIView*` the app handed over, as the raw-window-handle pair
/// `ash-window` needs to make a `VkSurface` from its `CAMetalLayer`.
struct UiKitView {
    view: NonNull<c_void>,
}

impl HasDisplayHandle for UiKitView {
    fn display_handle(&self) -> Result<DisplayHandle<'_>, HandleError> {
        // iOS has no display connection object: the display handle is empty and
        // the view's layer carries everything the surface needs.
        Ok(DisplayHandle::uikit())
    }
}

impl HasWindowHandle for UiKitView {
    fn window_handle(&self) -> Result<WindowHandle<'_>, HandleError> {
        // SAFETY: the app keeps the `UIView` alive for as long as the
        // presenter exists and hands over a live pointer; the raw handle is
        // only borrowed for the duration of the `VulkanPresenter::new` call.
        let raw = RawWindowHandle::UiKit(UiKitWindowHandle::new(self.view));
        unsafe { Ok(WindowHandle::borrow_raw(raw)) }
    }
}

/// What a presentation backend does with a frame.
#[derive(Clone, Copy, PartialEq, Eq)]
enum BackendMode {
    /// no presenter: the app reads the screens back (A0/software path)
    Readback,
    /// the renderer's GPU images go straight to the swapchain
    Direct,
    /// the renderer draws in software; its pixels are uploaded through the
    /// swapchain instead of being turned into a `CGImage`
    Uploaded,
}

impl BackendMode {
    fn label(self) -> &'static str {
        match self {
            BackendMode::Readback => "readback",
            BackendMode::Direct => "direct",
            BackendMode::Uploaded => "uploaded",
        }
    }
}

/// How the two screens are arranged on the layer, as the app passes it over the
/// C ABI: `zk_presenter_set_layout`, `zk_present_layout_size` and
/// `zk_present_touch_map` all take the same number.
///
/// | number | arrangement |
/// |---|---|
/// | 0 | stacked: upper screen above the lower one (the console) |
/// | 1 | side by side: upper on the left, lower on the right |
/// | 2 | upper screen only |
/// | 3 | lower screen only |
/// | 4 | large upper screen with the lower one small at its lower right |
/// | 5 | large upper screen with the lower one small at its upper right |
/// | 6 | large upper screen on the left, the two screens small and stacked on the right, upper above lower |
/// | 7 | upper screen across the top, lower screen below it at the same width |
/// | 8 | custom: the app gives both screens' places itself |
pub const ZK_LAYOUT_STACKED: u32 = 0;
pub const ZK_LAYOUT_SIDE_BY_SIDE: u32 = 1;
pub const ZK_LAYOUT_TOP_ONLY: u32 = 2;
pub const ZK_LAYOUT_BOTTOM_ONLY: u32 = 3;
pub const ZK_LAYOUT_LARGE_TOP: u32 = 4;
pub const ZK_LAYOUT_LARGE_TOP_RIGHT: u32 = 5;
pub const ZK_LAYOUT_HYBRID: u32 = 6;
pub const ZK_LAYOUT_TOP_FULL_WIDTH: u32 = 7;
pub const ZK_LAYOUT_CUSTOM: u32 = 8;

/// Which way the screens are turned inside the layer: north is the console's
/// own upright orientation, the other numbers rotate the picture clockwise.
pub const ZK_ORIENTATION_NORTH: u32 = 0;
pub const ZK_ORIENTATION_EAST: u32 = 1;
pub const ZK_ORIENTATION_SOUTH: u32 = 2;
pub const ZK_ORIENTATION_WEST: u32 = 3;

/// The arrangement for an ABI layout number, `None` for an unknown one.
fn screen_layout(value: u32) -> Option<ScreenLayout> {
    match value {
        ZK_LAYOUT_STACKED => Some(ScreenLayout::Stacked),
        ZK_LAYOUT_SIDE_BY_SIDE => Some(ScreenLayout::SideBySide),
        ZK_LAYOUT_TOP_ONLY => Some(ScreenLayout::TopOnly),
        ZK_LAYOUT_BOTTOM_ONLY => Some(ScreenLayout::BottomOnly),
        ZK_LAYOUT_LARGE_TOP => Some(ScreenLayout::LargeTop),
        ZK_LAYOUT_LARGE_TOP_RIGHT => Some(ScreenLayout::LargeTopRight),
        ZK_LAYOUT_HYBRID => Some(ScreenLayout::Hybrid),
        ZK_LAYOUT_TOP_FULL_WIDTH => Some(ScreenLayout::TopFullWidth),
        ZK_LAYOUT_CUSTOM => Some(ScreenLayout::Custom),
        _ => None,
    }
}

/// The screen orientation for an ABI orientation number, `None` for an unknown
/// one.
fn screen_orientation(value: u32) -> Option<ScreenOrientation> {
    match value {
        ZK_ORIENTATION_NORTH => Some(ScreenOrientation::North),
        ZK_ORIENTATION_EAST => Some(ScreenOrientation::East),
        ZK_ORIENTATION_SOUTH => Some(ScreenOrientation::South),
        ZK_ORIENTATION_WEST => Some(ScreenOrientation::West),
        _ => None,
    }
}

/// The pixels an arrangement takes at the console's own resolution, with the
/// console arrangement turned when the orientation is a quarter turn: stacked
/// is 400x480 upright and 480x400 turned, side by side is 720x240 upright and
/// 240x720 turned. This is the drawable size that shows the arrangement without
/// letterboxing; the presenter scales the screens to whatever drawable it is
/// actually given.
fn layout_pixel_size(arrangement: ScreenLayout, orientation: ScreenOrientation) -> (u32, u32) {
    let (width, height) = arrangement.size(TOP_WIDTH);
    if orientation.is_portrait() {
        (height, width)
    } else {
        (width, height)
    }
}

/// The opaque handle Swift holds: one Vulkan presenter and the layer size its
/// swapchain is for.
pub struct PresenterHandle {
    presenter: VulkanPresenter,
    /// Drawable size in pixels, as the app last reported it.
    size: (u32, u32),
    /// Whether the first presented frame already logged which path it took.
    logged_mode: bool,
}

/// What presenting a frame of `system` through a presenter will do: the
/// renderer's images straight to the swapchain, or CPU pixels uploaded through
/// it. `presented` is false for a `zk_create` system, which has no presenter and
/// is read back for `CGImage` display.
fn presentation_mode(system: &System, presented: bool) -> BackendMode {
    if !presented {
        return BackendMode::Readback;
    }
    if system.gpu.shows_directly() {
        BackendMode::Direct
    } else {
        BackendMode::Uploaded
    }
}

/// One screen's pixels for the presenter: either the renderer's GPU image or a
/// CPU buffer that the presenter uploads. Keeps whichever buffer alive for the
/// duration of the present call.
enum PresentScreen {
    Gpu {
        image: zakuro_gpu::GpuScreen,
        width: u32,
        height: u32,
    },
    Cpu {
        /// `(pixels, width, height)` as `read_screen_scaled` returns it.
        screen: zakuro_core::Screen,
    },
}

impl PresentScreen {
    fn image(&self) -> ScreenImage<'_> {
        match self {
            PresentScreen::Gpu {
                image,
                width,
                height,
            } => ScreenImage {
                width: *width,
                height: *height,
                pixels: &[],
                gpu: Some(*image),
            },
            PresentScreen::Cpu { screen } => ScreenImage {
                width: screen.1,
                height: screen.2,
                pixels: &screen.0,
                gpu: None,
            },
        }
    }
}

/// Reads a screen for the presenter. With a shared device and the hardware
/// renderer on, that is the image on the GPU; otherwise it is the console's
/// pixels (read back by Zakuro's own helpers, exactly as `zk_read_screen`
/// would) that the presenter uploads. Must run on the serial queue.
fn present_screen(system: &mut System, screen: Screen) -> PresentScreen {
    // a plugin framework with its menu up writes the screens itself,
    // into guest memory: the GPU's own screen images predate that, so
    // read the screens back from memory for as long as it drives them
    if !system.plugin_drives_display() {
        if let Some(image) = system.gpu_screen(screen) {
            let scale = system.gpu.scale();
            return PresentScreen::Gpu {
                image,
                width: screen.width() * scale,
                height: screen.height() * scale,
            };
        }
    }
    PresentScreen::Cpu {
        screen: system.read_screen_scaled(screen),
    }
}

/// Creates a presenter for the app's `UIView` and the `CAMetalLayer` it backs.
///
/// `ui_view` is an `Unmanaged.passUnretained(view).toOpaque()` pointer to a
/// `UIView` whose `layerClass` is `CAMetalLayer` (or whose layer already is
/// one); `width` and `height` are the drawable size in pixels. Call on the
/// main queue, before [`zk_create_presented`].
///
/// Returns an opaque handle, or `NULL` when a Vulkan device/surface/swapchain
/// cannot be made (no MoltenVK in the app, an unsupported GPU, a zero size,
/// ...). The reason is in [`crate::zk_last_error`] on the calling thread and in
/// the log. The app is expected to fall back to `zk_create` + `zk_read_screen`
/// when this returns `NULL`.
///
/// The view must stay alive until [`zk_presenter_destroy`].
///
/// # Safety
///
/// `ui_view` must be `NULL` or a pointer to a live `UIView` that stays alive
/// until the presenter is destroyed. The returned pointer must be freed with
/// [`zk_presenter_destroy`] and not used afterwards; never free it with
/// `free()`.
#[no_mangle]
pub extern "C" fn zk_presenter_create(
    ui_view: *mut c_void,
    width: u32,
    height: u32,
) -> *mut c_void {
    let Some(view) = NonNull::new(ui_view) else {
        set_last_error("zk_presenter_create: ui_view is NULL");
        return ptr::null_mut();
    };
    // A zero-sized layer cannot back a swapchain. The app reports the size it
    // laid the view out at and resizes when that changes; a zero here is a
    // caller bug worth an error rather than a silently broken presenter.
    if width == 0 || height == 0 {
        set_last_error(format!(
            "zk_presenter_create: drawable size is {width}x{height}; the layer needs a size"
        ));
        return ptr::null_mut();
    }

    perf::install_logger();
    match VulkanPresenter::new(&UiKitView { view }, (width, height)) {
        Ok(presenter) => {
            let shared = presenter.shared_device();
            eprintln!(
                "zk_presenter_create: CAMetalLayer presentation {}x{}, {}{}",
                width,
                height,
                if shared.is_some() {
                    "sharing the renderer's Vulkan device (no screen readback)"
                } else {
                    "presenter owns its Vulkan device (screens will be uploaded)"
                },
                if presenter.waits_for_display() {
                    ", presents wait for the display (FIFO)"
                } else {
                    ""
                }
            );
            Box::into_raw(Box::new(PresenterHandle {
                presenter,
                size: (width, height),
                logged_mode: false,
            })) as *mut c_void
        }
        Err(error) => {
            let message = format!(
                "zk_presenter_create: could not present on the CAMetalLayer (is MoltenVK in \
                 the app?): {error}"
            );
            eprintln!("{message}");
            set_last_error(message);
            ptr::null_mut()
        }
    }
}

/// Resizes the presenter's swapchain to a new drawable size in pixels.
///
/// Call it from the main queue when the app's view is laid out again (rotation,
/// split view, a new screen). The swapchain is rebuilt on the next
/// [`zk_present`]; that call reports `1` (out of date) once, and the frame
/// after it presents normally. Returns 0, or -1 for a `NULL` presenter or a
/// zero size.
#[no_mangle]
pub extern "C" fn zk_presenter_resize(presenter: *mut c_void, width: u32, height: u32) -> i32 {
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_mut() }) else {
        return -1;
    };
    if width == 0 || height == 0 {
        return -1;
    }
    if presenter.size == (width, height) {
        return 0;
    }
    presenter.size = (width, height);
    presenter.presenter.resize(width, height);
    eprintln!("zk_presenter_resize: CAMetalLayer drawable now {width}x{height}");
    0
}

/// Sets how the screens are arranged on the layer, from the next
/// [`zk_present`] on.
///
/// The layout is one of [`ZK_LAYOUT_STACKED`], [`ZK_LAYOUT_SIDE_BY_SIDE`],
/// [`ZK_LAYOUT_TOP_ONLY`], [`ZK_LAYOUT_BOTTOM_ONLY`], [`ZK_LAYOUT_LARGE_TOP`],
/// [`ZK_LAYOUT_LARGE_TOP_RIGHT`], [`ZK_LAYOUT_HYBRID`],
/// [`ZK_LAYOUT_TOP_FULL_WIDTH`] or [`ZK_LAYOUT_CUSTOM`]; a custom layout takes
/// its two places from [`zk_presenter_set_custom_viewports`]. The app normally
/// picks the layer's drawable size with
/// [`zk_present_layout_size`] for the same layout, so the screens fill the layer
/// instead of being letterboxed; a different drawable still presents, scaled to
/// fit and centred. The layout is a presenter call like [`zk_present`], so
/// change it on the runtime's serial queue while a system is presenting (the
/// next frame uses it), or on the main queue before a load starts. Returns 0,
/// or -1 for a `NULL` presenter or an unknown layout.
#[no_mangle]
pub extern "C" fn zk_presenter_set_layout(presenter: *mut c_void, layout: u32) -> i32 {
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_mut() }) else {
        return -1;
    };
    let Some(arrangement) = screen_layout(layout) else {
        let message = format!("zk_presenter_set_layout: unknown layout {layout}");
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    };
    eprintln!("zk_presenter_set_layout: screens arranged {arrangement:?}");
    presenter.presenter.set_layout(arrangement);
    0
}

/// Sets which way the screens are turned on the layer, from the next
/// [`zk_present`] on: [`ZK_ORIENTATION_NORTH`] is upright, the other numbers
/// rotate the picture clockwise. Used with [`zk_presenter_set_layout`] for the
/// console arrangement held sideways, where the stacked screens become two
/// columns. A call like the others: runtime serial queue while presenting, main
/// queue before a load. Returns 0, or -1 for a `NULL` presenter or an unknown
/// orientation.
#[no_mangle]
pub extern "C" fn zk_presenter_set_orientation(presenter: *mut c_void, orientation: u32) -> i32 {
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_mut() }) else {
        return -1;
    };
    let Some(turned) = screen_orientation(orientation) else {
        let message = format!("zk_presenter_set_orientation: unknown orientation {orientation}");
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    };
    eprintln!("zk_presenter_set_orientation: screens turned {turned:?}");
    presenter.presenter.set_orientation(turned);
    0
}

/// One rectangle in normalised drawable pixels, `[left, top, width, height]`, if
/// it is a real place inside the layer: finite, w/ a size, inside 0..1.
fn normalised_rect(rect: [f32; 4]) -> Option<[f32; 4]> {
    let [left, top, width, height] = rect;
    if ![left, top, width, height].iter().all(|value| value.is_finite()) {
        return None;
    }
    // the app's own arithmetic can land a hair over 1.0 at the layer's edges
    const EDGE: f32 = 0.001;
    if left < 0.0 || top < 0.0 || width <= 0.0 || height <= 0.0 {
        return None;
    }
    if left + width > 1.0 + EDGE || top + height > 1.0 + EDGE {
        return None;
    }
    Some(rect)
}

/// The custom layout's two rectangles, if the app gave two real ones inside the
/// layer.
fn custom_viewports(top: [f32; 4], bottom: [f32; 4]) -> Option<CustomViewports> {
    Some(CustomViewports {
        top: normalised_rect(top)?,
        bottom: normalised_rect(bottom)?,
    })
}

/// Sets where the custom layout draws the two screens, from the next
/// [`zk_present`] on. Call it together with
/// [`zk_presenter_set_layout`]`(presenter, ZK_LAYOUT_CUSTOM)`.
///
/// The rectangles are normalised drawable pixels, `(left, top, width, height)`
/// from the layer's top left; the app has already aspect-fitted each screen's
/// picture inside the user's rectangle (upper 400:240, lower 320:240), so the
/// presenter draws each screen into exactly its rectangle and leaves the rest
/// black. They persist for that presenter until replaced. The picture is drawn
/// upright unless [`zk_presenter_set_custom_rotation`] turns it. Returns 1, 0
/// for rectangles that are not real places inside the layer (the reason is in
/// [`crate::zk_last_error`]), or -1 for a `NULL` presenter.
#[no_mangle]
pub extern "C" fn zk_presenter_set_custom_viewports(
    presenter: *mut c_void,
    top_x: f32,
    top_y: f32,
    top_w: f32,
    top_h: f32,
    bottom_x: f32,
    bottom_y: f32,
    bottom_w: f32,
    bottom_h: f32,
) -> i32 {
    if presenter.is_null() {
        return -1;
    }
    let Some(custom) = custom_viewports(
        [top_x, top_y, top_w, top_h],
        [bottom_x, bottom_y, bottom_w, bottom_h],
    ) else {
        let message = format!(
            "zk_presenter_set_custom_viewports: the places must be two rectangles inside the \
             layer: top ({top_x}, {top_y}, {top_w}, {top_h}), bottom ({bottom_x}, {bottom_y}, \
             {bottom_w}, {bottom_h})"
        );
        eprintln!("{message}");
        set_last_error(message);
        return 0;
    };
    // SAFETY: the pointer is non-NULL and, like every presenter call, a live
    // handle on the calling queue.
    let presenter = unsafe { &mut *(presenter as *mut PresenterHandle) };
    eprintln!(
        "zk_presenter_set_custom_viewports: top {:?}, bottom {:?}",
        custom.top, custom.bottom
    );
    presenter.presenter.set_custom_viewports(custom);
    1
}

/// Sets how the custom layout turns each screen's picture inside its rectangle,
/// from the next [`zk_present`] on. The values are the same [`ZK_ORIENTATION_*`]
/// quarter turns as [`zk_presenter_set_orientation`]: north is the console's
/// upright picture, the other numbers rotate the picture clockwise inside the
/// app's rectangle. The custom layout no longer needs the readback path for a
/// turned screen. North is the default. Returns 0, or -1 for a `NULL` presenter
/// or an unknown rotation.
#[no_mangle]
pub extern "C" fn zk_presenter_set_custom_rotation(presenter: *mut c_void, rotation: u32) -> i32 {
    if presenter.is_null() {
        return -1;
    }
    let Some(turned) = screen_orientation(rotation) else {
        let message = format!("zk_presenter_set_custom_rotation: unknown rotation {rotation}");
        eprintln!("{message}");
        set_last_error(message);
        return -1;
    };
    // SAFETY: the pointer is non-NULL and, like every presenter call, a live
    // handle on the calling queue.
    let presenter = unsafe { &mut *(presenter as *mut PresenterHandle) };
    eprintln!("zk_presenter_set_custom_rotation: screens turned {turned:?}");
    presenter.presenter.set_custom_rotation(turned);
    0
}

/// Swaps which screen's picture the presenter draws in each place, from the next
/// [`zk_present`] on, for every layout ([`ZK_LAYOUT_*`], custom included): the
/// upper screen's picture goes where the lower screen's is drawn and the other
/// way round. The places themselves don't move, so a preset looks exactly as
/// before while `swap` is 0 (the default). The app keeps its `UI.swapScreens`
/// setting and calls this on load and when the Swap screens button toggles.
/// [`zk_present_touch_map`] and [`zk_present_custom_touch_map`] take the same
/// flag: while swapped they map into the upper place, where the lower screen's
/// picture is drawn. Returns 0, or -1 for a `NULL` presenter.
#[no_mangle]
pub extern "C" fn zk_presenter_set_screen_swap(presenter: *mut c_void, swap: u32) -> i32 {
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_mut() }) else {
        return -1;
    };
    eprintln!("zk_presenter_set_screen_swap: screens swapped {}", swap != 0);
    presenter.presenter.set_screen_swap(swap != 0);
    0
}

/// Reports the drawable size, in pixels, that shows a layout without
/// letterboxing: the two 3DS screens at their own resolution, arranged and
/// turned as asked.
///
/// `layout` and `orientation` take the same numbers as
/// [`zk_presenter_set_layout`] and [`zk_presenter_set_orientation`]. The app
/// gives its `CAMetalLayer` this size and passes the same layout/orientation to
/// the presenter, so every screen pixel maps to the layer. Returns 1 and writes
/// both outputs, or 0 for an unknown layout/orientation, the custom layout (no
/// fixed size: the app gives the layer its own) or a `NULL` output.
///
/// # Safety
///
/// `out_width` and `out_height` must be `NULL` or point to writable `uint32_t`s;
/// they are only written when the function returns 1.
#[no_mangle]
pub extern "C" fn zk_present_layout_size(
    layout: u32,
    orientation: u32,
    out_width: *mut u32,
    out_height: *mut u32,
) -> i32 {
    if out_width.is_null() || out_height.is_null() {
        return 0;
    }
    let (Some(arrangement), Some(turned)) =
        (screen_layout(layout), screen_orientation(orientation))
    else {
        return 0;
    };
    // the custom layout has no fixed size: the app gives the layer its own
    if arrangement == ScreenLayout::Custom {
        return 0;
    }
    let (width, height) = layout_pixel_size(arrangement, turned);
    // SAFETY: both pointers were checked non-NULL and the caller guarantees they
    // are writable.
    unsafe {
        *out_width = width;
        *out_height = height;
    }
    1
}

/// Releases a presenter returned by [`zk_presenter_create`].
///
/// Release the systems loaded with [`zk_create_presented`] first (or at least
/// stop using them): their renderer holds the device the presenter shares and
/// their screens live in its images. `NULL` is a no-op.
///
/// # Safety
///
/// `presenter` must be `NULL` or a pointer returned by [`zk_presenter_create`]
/// that has not been destroyed yet.
#[no_mangle]
pub extern "C" fn zk_presenter_destroy(presenter: *mut c_void) {
    if presenter.is_null() {
        return;
    }
    // SAFETY: the pointer came from `Box::into_raw` in `zk_presenter_create`
    // and is freed exactly once here; the ABI requires the caller to stop using
    // it afterwards.
    drop(unsafe { Box::from_raw(presenter as *mut PresenterHandle) });
    eprintln!("zk_presenter_destroy: CAMetalLayer presentation released");
}

/// 1 when the presenter made a Vulkan device it can share with the renderer
/// (so the screens can be shown straight from the GPU), 0 when it owns a plain
/// device and screens will be uploaded, -1 for a `NULL` presenter.
#[no_mangle]
pub extern "C" fn zk_presenter_shared_device(presenter: *mut c_void) -> i32 {
    // SAFETY: `presenter` is NULL or a live handle on the caller's serial queue;
    // only read here.
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_ref() }) else {
        return -1;
    };
    if presenter.presenter.shared_device().is_some() {
        1
    } else {
        0
    }
}

/// Loads a decrypted ROM with presentation on the Swift app's `CAMetalLayer`.
///
/// Same as [`crate::zk_create`], but the 3D is drawn on the Vulkan device that
/// belongs to `presenter` (the GPU renderer is requested even when the
/// build-time `ZAKURO_IOS_HARDWARE` switch is off), so the screens the
/// renderer draws are shown straight from the GPU by [`zk_present`]. When the
/// renderer cannot start on that device the loader falls back to software and
/// [`zk_present`] uploads the pixels through the same layer instead; the app
/// then never needs `zk_read_screen`.
///
/// Returns `NULL` on failure with the reason in [`crate::zk_last_error`]. The
/// app should then fall back to `zk_create` (the readback path). The system must
/// be destroyed with `zk_destroy` and the presenter with
/// [`zk_presenter_destroy`] before the view goes away; see the module notes for
/// the order.
///
/// # Safety
///
/// `rom_path` and `data_dir` follow [`crate::zk_create`]'s contract;
/// `presenter` must be `NULL` or a live handle from [`zk_presenter_create`].
#[no_mangle]
pub extern "C" fn zk_create_presented(
    rom_path: *const std::ffi::c_char,
    data_dir: *const std::ffi::c_char,
    presenter: *mut c_void,
) -> *mut c_void {
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_ref() }) else {
        set_last_error(
            "zk_create_presented: presenter is NULL; use zk_create for the readback path",
        );
        return ptr::null_mut();
    };
    // The renderer draws on the presenter's device when it can share it with
    // the swapchain. `None` (the presenter could not make a shareable device)
    // still presents: the renderer makes its own device, the screens are read
    // back and uploaded, and the app's display path is unchanged.
    let device: Option<Arc<zakuro_gpu::SharedDevice>> = presenter.presenter.shared_device();
    crate::create_system(rom_path, data_dir, device, true)
}

/// Presents the frame that [`crate::zk_run_frame`] just drew on the presenter's
/// `CAMetalLayer`.
///
/// With a system from [`zk_create_presented`] this is the app's whole display
/// path: the upper (3D) and lower (2D) screens are shown stacked the way the
/// console is, with no `zk_read_screen` and no `CGImage`. Call it on the same
/// serial queue as `zk_run_frame`, once per completed frame.
///
/// Returns 0 when the frame was handed to the display, 1 when the swapchain is
/// out of date and was rebuilt (just continue; the next frame presents
/// normally), -1 for a `NULL`/unusable system or presenter, and -2 when
/// presenting failed (the reason goes to the log and [`crate::zk_last_error`];
/// the app can keep trying or fall back to the readback path).
///
/// # Safety
///
/// `system` must be `NULL` or a live handle from `zk_create`/
/// [`zk_create_presented`]; `presenter` must be `NULL` or a live handle from
/// [`zk_presenter_create`]. No other call may use either handle at the same
/// time.
#[no_mangle]
pub extern "C" fn zk_present(system: *mut c_void, presenter: *mut c_void) -> i32 {
    let Some(system) = (unsafe { (system as *mut System).as_mut() }) else {
        return -1;
    };
    let Some(presenter) = (unsafe { (presenter as *mut PresenterHandle).as_mut() }) else {
        return -1;
    };

    let top = present_screen(system, Screen::Top);
    let bottom = present_screen(system, Screen::Bottom);
    // The app shows no 3D yet; an empty right eye is what the presenter expects
    // from a title that draws in 2D.
    let right = ScreenImage {
        width: 0,
        height: 0,
        pixels: &[],
        gpu: None,
    };
    let overlay = Overlay::default();

    if !presenter.logged_mode {
        presenter.logged_mode = true;
        eprintln!(
            "zk_present: presenting the screens on the CAMetalLayer, {}",
            presentation_mode(system, true).label()
        );
    }

    match presenter
        .presenter
        .present(top.image(), bottom.image(), right, &overlay)
    {
        Ok(()) => 0,
        Err(PresentError::OutOfDate) => 1,
        Err(error) => {
            let message = format!("zk_present: presenting failed: {error}");
            eprintln!("{message}");
            set_last_error(message);
            -2
        }
    }
}

/// How a loaded system puts its screens on the display, for the app's status
/// line and logs:
///
/// - `0`: no presenter (`zk_create`): the app reads the screens back and shows
///   them as `CGImage`;
/// - `1`: the presenter shows the renderer's GPU images directly (no readback);
/// - `2`: the presenter uploads CPU pixels (the renderer is software, or the
///   device is not shared); the display path is still the Metal layer, not
///   `CGImage`.
///
/// Pass the presenter the system was loaded with (the one given to
/// [`zk_create_presented`]), or `NULL` when it was loaded with `zk_create`.
/// Returns 0 for a `NULL` system or `NULL` presenter.
#[no_mangle]
pub extern "C" fn zk_present_mode(system: *mut c_void, presenter: *mut c_void) -> i32 {
    // SAFETY: `system` is NULL or a live handle on the caller's serial queue;
    // only read here.
    let Some(system) = (unsafe { (system as *mut System).as_ref() }) else {
        return 0;
    };
    match presentation_mode(system, !presenter.is_null()) {
        BackendMode::Readback => 0,
        BackendMode::Direct => 1,
        BackendMode::Uploaded => 2,
    }
}

/// Maps a touch in the presented Metal view to lower-screen pixels.
///
/// `width` and `height` are the drawable size in pixels that the presenter was
/// created/last resized for; `layout` and `orientation` take the same numbers as
/// [`zk_presenter_set_layout`] and [`zk_presenter_set_orientation`] — pass what
/// the presenter is configured with. `x` and `y` are the touch position
/// normalised to `0.0 ... 1.0` from the view's top-left, so the caller does not
/// have to care about points versus pixels. `swap` is
/// [`zk_presenter_set_screen_swap`]'s flag: 0 for normal, nonzero while the
/// presenter draws the lower screen's picture in the upper place.
///
/// The same layout the presenter uses decides where the point lands: the lower
/// screen's place normally, and the upper place while `swap` is nonzero (the
/// lower screen's picture is drawn there then). Points that are not on that
/// place are rejected, and a point on a turned layout is mapped back into the
/// lower screen's own upright pixels. Returns 1 and writes the lower-screen pixel
/// coordinates (`0...320`, `0...240`) to `out_x`/`out_y` when the point is on the
/// lower screen, 0 when it is not (the touch releases) or an argument is
/// missing/unknown.
///
/// # Safety
///
/// `out_x` and `out_y` must be `NULL` or point to writable `uint16_t`s; they
/// are only written when the function returns 1.
#[no_mangle]
pub extern "C" fn zk_present_touch_map(
    width: u32,
    height: u32,
    layout_id: u32,
    orientation_id: u32,
    swap: u32,
    x: f32,
    y: f32,
    out_x: *mut u16,
    out_y: *mut u16,
) -> i32 {
    if width == 0 || height == 0 || out_x.is_null() || out_y.is_null() {
        return 0;
    }
    let (Some(arrangement), Some(turned)) =
        (screen_layout(layout_id), screen_orientation(orientation_id))
    else {
        return 0;
    };
    let (top, bottom) = layout(width, height, arrangement, turned, TOP_WIDTH, false);
    // the lower screen's picture is drawn in its own place normally and in the
    // upper place while the app has swapped the screens
    let viewport = if swap != 0 { top } else { bottom };
    let Some(viewport) = viewport else {
        return 0;
    };
    if viewport.width <= 0.0 || viewport.height <= 0.0 {
        return 0;
    }
    let pixel_x = x * width as f32;
    let pixel_y = y * height as f32;
    let u = (pixel_x - viewport.x) / viewport.width;
    let v = (pixel_y - viewport.y) / viewport.height;
    if !(0.0..=1.0).contains(&u) || !(0.0..=1.0).contains(&v) {
        return 0;
    }
    // The presenter's vertex shader samples the screen turned by the same
    // clockwise angle the viewport was rotated by (present.vert), so undo that
    // turn here to land in the lower screen's own upright pixels.
    let (screen_u, screen_v) = match turned {
        ScreenOrientation::North => (u, v),
        ScreenOrientation::South => (1.0 - u, 1.0 - v),
        ScreenOrientation::East => (v, 1.0 - u),
        ScreenOrientation::West => (1.0 - v, u),
    };
    // The 3DS touch panel reports pixels within 320x240; round like a finger
    // landing between pixels and keep the last row/column addressable.
    let touch_x = (screen_u * 320.0).round().clamp(0.0, 320.0) as u16;
    let touch_y = (screen_v * 240.0).round().clamp(0.0, 240.0) as u16;
    // SAFETY: the pointers were checked non-NULL and the caller guarantees they
    // are writable.
    unsafe {
        *out_x = touch_x;
        *out_y = touch_y;
    }
    1
}

/// Maps a touch in the presented layer to lower-screen pixels when the presenter
/// draws the custom layout.
///
/// `drawable_w` and `drawable_h` are the layer's size in pixels; the rectangles
/// are the same normalised drawable pixels as
/// [`zk_presenter_set_custom_viewports`] (they are checked the same way); `x` and
/// `y` are the touch normalised to `0.0 ... 1.0` from the layer's top left;
/// `rotation` is the [`ZK_ORIENTATION_*`] value the presenter draws the custom
/// layout with. The rotation convention is the same as
/// [`zk_presenter_set_custom_rotation`] and [`zk_present_touch_map`]: the picture
/// is turned clockwise by that quarter turn inside the rectangle, so this undoes
/// the turn to land in the lower screen's own upright pixels (north keeps the
/// rectangle's `(u, v)`, east is `(v, 1 - u)`, south `(1 - u, 1 - v)`, west is
/// `(1 - v, u)`). `swap` is [`zk_presenter_set_screen_swap`]'s flag: normally
/// the point is mapped in the lower rectangle, and while `swap` is nonzero in
/// the upper rectangle, where the lower screen's picture is drawn then. Returns
/// 1 and writes the lower-screen pixel coordinates (`0...320`, `0...240`) when
/// the point is inside that rectangle, 0 when it is not, an argument is missing,
/// the rotation is unknown or a rectangle is not a real place.
///
/// # Safety
///
/// `out_x` and `out_y` must be `NULL` or point to writable `uint16_t`s; they are
/// only written when the function returns 1.
#[no_mangle]
pub extern "C" fn zk_present_custom_touch_map(
    drawable_w: u32,
    drawable_h: u32,
    top_x: f32,
    top_y: f32,
    top_w: f32,
    top_h: f32,
    bottom_x: f32,
    bottom_y: f32,
    bottom_w: f32,
    bottom_h: f32,
    x: f32,
    y: f32,
    rotation: u32,
    swap: u32,
    out_x: *mut u16,
    out_y: *mut u16,
) -> i32 {
    if drawable_w == 0 || drawable_h == 0 || out_x.is_null() || out_y.is_null() {
        return 0;
    }
    let Some(turned) = screen_orientation(rotation) else {
        return 0;
    };
    // both rectangles are checked: a bad upper one is a caller bug like a bad
    // lower one, even while only one of them is used
    let Some(top) = normalised_rect([top_x, top_y, top_w, top_h]) else {
        return 0;
    };
    let Some(bottom) = normalised_rect([bottom_x, bottom_y, bottom_w, bottom_h]) else {
        return 0;
    };
    // the lower screen's picture is drawn in its own rectangle normally and in
    // the upper rectangle while the app has swapped the screens
    let rect = if swap != 0 { top } else { bottom };
    let (drawable_w, drawable_h) = (drawable_w as f32, drawable_h as f32);
    let left = rect[0] * drawable_w;
    let top = rect[1] * drawable_h;
    let width = rect[2] * drawable_w;
    let height = rect[3] * drawable_h;
    let u = (x * drawable_w - left) / width;
    let v = (y * drawable_h - top) / height;
    if !(0.0..=1.0).contains(&u) || !(0.0..=1.0).contains(&v) {
        return 0;
    }
    // The presenter turns the picture clockwise inside the rectangle by the custom
    // rotation, so undo the same turn here to land in the screen's own upright
    // pixels (like zk_present_touch_map() does for a preset's rotation).
    let (screen_u, screen_v) = match turned {
        ScreenOrientation::North => (u, v),
        ScreenOrientation::South => (1.0 - u, 1.0 - v),
        ScreenOrientation::East => (v, 1.0 - u),
        ScreenOrientation::West => (1.0 - v, u),
    };
    // the app's rectangle is the lower screen's whole 320x240 picture, so its own
    // coordinates are the touch panel's
    let touch_x = (screen_u * 320.0).round().clamp(0.0, 320.0) as u16;
    let touch_y = (screen_v * 240.0).round().clamp(0.0, 240.0) as u16;
    // SAFETY: both pointers were checked non-NULL and the caller guarantees they
    // are writable.
    unsafe {
        *out_x = touch_x;
        *out_y = touch_y;
    }
    1
}

#[cfg(test)]
mod tests {
    use std::ffi::c_void;
    use std::ptr;

    use super::{
        zk_create_presented, zk_present, zk_present_custom_touch_map as raw_custom_touch_map,
        zk_present_layout_size, zk_present_mode, zk_present_touch_map as raw_touch_map,
        zk_presenter_create, zk_presenter_destroy, zk_presenter_resize,
        zk_presenter_set_custom_rotation, zk_presenter_set_custom_viewports,
        zk_presenter_set_layout, zk_presenter_set_orientation, zk_presenter_set_screen_swap,
        zk_presenter_shared_device, ZK_LAYOUT_BOTTOM_ONLY, ZK_LAYOUT_CUSTOM, ZK_LAYOUT_HYBRID,
        ZK_LAYOUT_LARGE_TOP_RIGHT, ZK_LAYOUT_SIDE_BY_SIDE, ZK_LAYOUT_STACKED,
        ZK_LAYOUT_TOP_FULL_WIDTH, ZK_LAYOUT_TOP_ONLY, ZK_ORIENTATION_EAST, ZK_ORIENTATION_NORTH,
        ZK_ORIENTATION_SOUTH, ZK_ORIENTATION_WEST,
    };

    /// Copies the calling thread's last error, if any.
    fn last_error_text() -> Option<String> {
        let pointer = crate::zk_last_error();
        if pointer.is_null() {
            return None;
        }
        // SAFETY: the pointer comes from `zk_last_error` and stays valid until
        // the next `zk_create`/`zk_last_error` call on this thread; read now.
        Some(
            unsafe { std::ffi::CStr::from_ptr(pointer) }
                .to_string_lossy()
                .into_owned(),
        )
    }

    /// A non-NULL pointer that is never dereferenced: the presenter creation
    /// checks the arguments before it touches the view.
    fn dangling_view() -> *mut c_void {
        ptr::NonNull::<c_void>::dangling().as_ptr()
    }

    /// [`zk_present_touch_map`] with the screens not swapped, the usual case.
    fn zk_present_touch_map(
        width: u32,
        height: u32,
        layout: u32,
        orientation: u32,
        x: f32,
        y: f32,
        out_x: *mut u16,
        out_y: *mut u16,
    ) -> i32 {
        raw_touch_map(width, height, layout, orientation, 0, x, y, out_x, out_y)
    }

    /// [`zk_present_custom_touch_map`] with the screens not swapped.
    #[allow(clippy::too_many_arguments)]
    fn zk_present_custom_touch_map(
        drawable_w: u32,
        drawable_h: u32,
        top_x: f32,
        top_y: f32,
        top_w: f32,
        top_h: f32,
        bottom_x: f32,
        bottom_y: f32,
        bottom_w: f32,
        bottom_h: f32,
        x: f32,
        y: f32,
        rotation: u32,
        out_x: *mut u16,
        out_y: *mut u16,
    ) -> i32 {
        raw_custom_touch_map(
            drawable_w, drawable_h, top_x, top_y, top_w, top_h, bottom_x, bottom_y, bottom_w,
            bottom_h, x, y, rotation, 0, out_x, out_y,
        )
    }

    #[test]
    fn touch_map_follows_the_swapped_screens() {
        let mut x = 0u16;
        let mut y = 0u16;

        // 400x480 stacked: normally the lower screen is the bottom band; while
        // swapped its picture is drawn in the top band
        assert_eq!(
            raw_touch_map(400, 480, ZK_LAYOUT_STACKED, ZK_ORIENTATION_NORTH, 1, 0.5, 0.25, &mut x, &mut y),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the picture in the top band");
        assert_eq!(
            raw_touch_map(400, 480, ZK_LAYOUT_STACKED, ZK_ORIENTATION_NORTH, 1, 0.5, 0.75, &mut x, &mut y),
            0,
            "the other band draws the upper screen now"
        );
        // unswapped the top band is not a touch surface
        assert_eq!(
            raw_touch_map(400, 480, ZK_LAYOUT_STACKED, ZK_ORIENTATION_NORTH, 0, 0.5, 0.25, &mut x, &mut y),
            0
        );

        // a turned layout turns the picture in the swapped place too
        assert_eq!(
            raw_touch_map(480, 400, ZK_LAYOUT_STACKED, ZK_ORIENTATION_EAST, 1, 0.75, 0.5, &mut x, &mut y),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the turned picture");
        // w/o swap that column is the upper screen's own
        assert_eq!(
            raw_touch_map(480, 400, ZK_LAYOUT_STACKED, ZK_ORIENTATION_EAST, 0, 0.75, 0.5, &mut x, &mut y),
            0
        );

        // upper screen only: swapped, its place draws the lower screen
        assert_eq!(
            raw_touch_map(400, 240, ZK_LAYOUT_TOP_ONLY, ZK_ORIENTATION_NORTH, 1, 0.5, 0.5, &mut x, &mut y),
            1
        );
        assert_eq!((x, y), (160, 120));
        // lower screen only: swapped, the lower screen isn't drawn anywhere
        assert_eq!(
            raw_touch_map(320, 240, ZK_LAYOUT_BOTTOM_ONLY, ZK_ORIENTATION_NORTH, 1, 0.5, 0.5, &mut x, &mut y),
            0
        );
    }

    #[test]
    fn custom_touch_map_follows_the_swapped_screens() {
        let mut x = 0u16;
        let mut y = 0u16;

        // the upper place covers the left half, the lower place the right half
        let left = [0.0, 0.0, 0.5, 1.0];
        let right = [0.5, 0.0, 0.5, 1.0];
        let map = |x: f32, y: f32, rotation: u32, swap: u32, out: (&mut u16, &mut u16)| {
            raw_custom_touch_map(
                1000, 500, left[0], left[1], left[2], left[3], right[0], right[1], right[2],
                right[3], x, y, rotation, swap, out.0, out.1,
            )
        };
        // normal: the point goes into the lower (right) rectangle
        assert_eq!(map(0.75, 0.25, ZK_ORIENTATION_NORTH, 0, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (160, 60), "the right half's own pixel");
        // swapped: the lower screen's picture is in the upper (left) rectangle
        assert_eq!(map(0.25, 0.25, ZK_ORIENTATION_NORTH, 1, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (160, 60), "the left half's own pixel");
        // any nonzero swap counts
        assert_eq!(map(0.25, 0.25, ZK_ORIENTATION_NORTH, 2, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (160, 60));
        // the old lower rectangle draws the upper screen while swapped
        assert_eq!(map(0.75, 0.25, ZK_ORIENTATION_NORTH, 1, (&mut x, &mut y)), 0);

        // the rotation undoes in the swapped rectangle too: east turns (u, v)
        // into (v, 1 - u)
        assert_eq!(
            raw_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.5, 0.5, 0.5, 0.5, 0.25, 0.25,
                ZK_ORIENTATION_EAST, 1, &mut x, &mut y
            ),
            1
        );
        assert_eq!((x, y), (80, 180), "the turned picture's own pixel");
    }

    #[test]
    fn null_view_is_reported() {
        crate::clear_last_error();
        assert!(zk_presenter_create(ptr::null_mut(), 400, 480).is_null());
        let message = last_error_text().expect("a NULL view must set an error");
        assert!(message.contains("ui_view is NULL"), "unexpected: {message}");
    }

    #[test]
    fn zero_size_is_reported() {
        crate::clear_last_error();
        assert!(zk_presenter_create(dangling_view(), 0, 480).is_null());
        let message = last_error_text().expect("a zero size must set an error");
        assert!(
            message.contains("drawable size is 0x480"),
            "unexpected: {message}"
        );
    }

    #[test]
    fn presenter_calls_need_a_presenter() {
        assert_eq!(zk_presenter_resize(ptr::null_mut(), 400, 480), -1);
        assert_eq!(zk_presenter_shared_device(ptr::null_mut()), -1);
        assert_eq!(
            zk_presenter_set_custom_viewports(
                ptr::null_mut(),
                0.0,
                0.0,
                1.0,
                1.0,
                0.0,
                0.0,
                1.0,
                1.0
            ),
            -1
        );
        assert_eq!(
            zk_presenter_set_custom_rotation(ptr::null_mut(), ZK_ORIENTATION_NORTH),
            -1
        );
        assert_eq!(zk_presenter_set_screen_swap(ptr::null_mut(), 1), -1);
        assert_eq!(
            zk_presenter_set_layout(ptr::null_mut(), ZK_LAYOUT_STACKED),
            -1
        );
        assert_eq!(
            zk_presenter_set_orientation(ptr::null_mut(), ZK_ORIENTATION_NORTH),
            -1
        );
        // Destroying NULL is a no-op, not a fault.
        zk_presenter_destroy(ptr::null_mut());
    }

    #[test]
    fn unknown_layout_and_orientation_are_rejected() {
        crate::clear_last_error();
        assert_eq!(zk_presenter_set_layout(ptr::null_mut(), 99), -1);
        assert_eq!(zk_presenter_set_orientation(ptr::null_mut(), 99), -1);
        // the custom rotation is one of the same quarter turns; its check comes
        // before the presenter is touched, so a dangling pointer is safe here
        crate::clear_last_error();
        assert_eq!(zk_presenter_set_custom_rotation(dangling_view(), 99), -1);
        let message = last_error_text().expect("a bad rotation must set an error");
        assert!(message.contains("unknown rotation 99"), "unexpected: {message}");
        let mut width = 0u32;
        let mut height = 0u32;
        assert_eq!(
            zk_present_layout_size(99, ZK_ORIENTATION_NORTH, &mut width, &mut height),
            0
        );
        assert_eq!(
            zk_present_layout_size(ZK_LAYOUT_STACKED, 99, &mut width, &mut height),
            0
        );
        assert_eq!(
            zk_present_layout_size(
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                ptr::null_mut(),
                &mut height
            ),
            0
        );
    }

    #[test]
    fn layout_size_reports_the_console_combinations() {
        let mut width = 0u32;
        let mut height = 0u32;
        for (layout, orientation, expected) in [
            // the console's stacked screens, upright and turned a quarter
            (ZK_LAYOUT_STACKED, ZK_ORIENTATION_NORTH, (400, 480)),
            (ZK_LAYOUT_STACKED, ZK_ORIENTATION_EAST, (480, 400)),
            (ZK_LAYOUT_STACKED, ZK_ORIENTATION_SOUTH, (400, 480)),
            (ZK_LAYOUT_STACKED, ZK_ORIENTATION_WEST, (480, 400)),
            // the two screens in one row, upright and turned
            (ZK_LAYOUT_SIDE_BY_SIDE, ZK_ORIENTATION_NORTH, (720, 240)),
            (ZK_LAYOUT_SIDE_BY_SIDE, ZK_ORIENTATION_EAST, (240, 720)),
            // one screen at a time
            (ZK_LAYOUT_TOP_ONLY, ZK_ORIENTATION_NORTH, (400, 240)),
            (ZK_LAYOUT_TOP_ONLY, ZK_ORIENTATION_EAST, (240, 400)),
            (ZK_LAYOUT_BOTTOM_ONLY, ZK_ORIENTATION_NORTH, (320, 240)),
            (ZK_LAYOUT_BOTTOM_ONLY, ZK_ORIENTATION_EAST, (240, 320)),
            // round 3: a big top screen with a small lower one at its upper
            // right, the hybrid's two small screens on the right, and the
            // portrait top screen across the top of the lower one
            (ZK_LAYOUT_LARGE_TOP_RIGHT, ZK_ORIENTATION_NORTH, (543, 240)),
            (ZK_LAYOUT_LARGE_TOP_RIGHT, ZK_ORIENTATION_EAST, (240, 543)),
            (ZK_LAYOUT_HYBRID, ZK_ORIENTATION_NORTH, (578, 240)),
            (ZK_LAYOUT_HYBRID, ZK_ORIENTATION_EAST, (240, 578)),
            (ZK_LAYOUT_TOP_FULL_WIDTH, ZK_ORIENTATION_NORTH, (400, 540)),
            (ZK_LAYOUT_TOP_FULL_WIDTH, ZK_ORIENTATION_SOUTH, (400, 540)),
        ] {
            assert_eq!(
                zk_present_layout_size(layout, orientation, &mut width, &mut height),
                1,
                "layout {layout} orientation {orientation}"
            );
            assert_eq!(
                (width, height),
                expected,
                "layout {layout} orientation {orientation}"
            );
        }
    }

    #[test]
    fn the_custom_layout_has_no_layout_size() {
        // the app gives the custom layer its own full size, so there is no
        // arrangement size to report
        let mut width = 99u32;
        let mut height = 99u32;
        assert_eq!(
            zk_present_layout_size(
                ZK_LAYOUT_CUSTOM,
                ZK_ORIENTATION_NORTH,
                &mut width,
                &mut height
            ),
            0
        );
        assert_eq!((width, height), (99, 99), "the outputs stay untouched");
    }

    #[test]
    fn presented_create_needs_a_presenter() {
        crate::clear_last_error();
        let system = zk_create_presented(ptr::null(), ptr::null(), ptr::null_mut());
        assert!(system.is_null());
        let message = last_error_text().expect("a NULL presenter must set an error");
        assert!(
            message.contains("presenter is NULL"),
            "unexpected: {message}"
        );
    }

    #[test]
    fn present_needs_both_handles() {
        assert_eq!(zk_present(ptr::null_mut(), ptr::null_mut()), -1);
        // A NULL system is rejected before the presenter is touched.
        assert_eq!(zk_present(ptr::null_mut(), dangling_view()), -1);
    }

    #[test]
    fn null_system_presents_as_readback() {
        assert_eq!(zk_present_mode(ptr::null_mut(), ptr::null_mut()), 0);
        assert_eq!(zk_present_mode(ptr::null_mut(), dangling_view()), 0);
    }

    #[test]
    fn present_mode_follows_the_presenter() {
        // A System with no ROM and no hardware renderer is enough to exercise
        // the readback/uploaded distinction: it never presents.
        let mut system = Box::new(zakuro_core::System::new(zakuro_core::Config::default()));
        let handle = &mut *system as *mut zakuro_core::System as *mut c_void;
        // No presenter: the pre-A1 readback path.
        assert_eq!(zk_present_mode(handle, ptr::null_mut()), 0);
        // A presenter is attached, but this system has no GPU renderer, so its
        // pixels would be uploaded through the Metal layer.
        assert_eq!(zk_present_mode(handle, dangling_view()), 2);
    }

    #[test]
    fn touch_map_lands_on_the_lower_screen() {
        let mut x = 0u16;
        let mut y = 0u16;

        // 400x480 is the console's own layout: the lower screen is 320x240,
        // centred under the upper one (a 40 pixel margin each side).
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the centre of the lower screen");

        // The upper screen is not a touch surface.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.25,
                &mut x,
                &mut y
            ),
            0
        );
        // Nor is the console's side margin beside the lower screen.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.05,
                0.75,
                &mut x,
                &mut y
            ),
            0
        );

        // Its top-left corner is the lower screen's (0, 0); the bottom-right
        // edge rounds to the last addressable pixel.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.1,
                0.5,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (0, 0));
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.9,
                1.0,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (320, 240));

        // Missing outputs just fail instead of writing.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                ptr::null_mut(),
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                ptr::null_mut()
            ),
            0
        );
        // A zero drawable size has no layout to map.
        assert_eq!(
            zk_present_touch_map(
                0,
                0,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            0
        );
    }

    #[test]
    fn touch_map_keeps_the_normalised_position_across_sizes() {
        let mut x = 0u16;
        let mut y = 0u16;
        // Twice the pixels, same shape: the same normalised point maps to the
        // same console pixel.
        assert_eq!(
            zk_present_touch_map(
                800,
                960,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120));
        // A wider window letterboxes; the same normalised point on the layer
        // still maps to the middle of the lower screen.
        assert_eq!(
            zk_present_touch_map(
                800,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120));
    }

    #[test]
    fn touch_map_follows_the_other_layouts() {
        let mut x = 0u16;
        let mut y = 0u16;

        // Side by side in a 720x240 drawable: the lower screen is the right
        // half, so the middle of the drawable is the upper screen.
        assert_eq!(
            zk_present_touch_map(
                720,
                240,
                ZK_LAYOUT_SIDE_BY_SIDE,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.5,
                &mut x,
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_touch_map(
                720,
                240,
                ZK_LAYOUT_SIDE_BY_SIDE,
                ZK_ORIENTATION_NORTH,
                560.0 / 720.0,
                0.5,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the right-hand screen");

        // The upper-only layout has no touch surface at all.
        assert_eq!(
            zk_present_touch_map(
                400,
                240,
                ZK_LAYOUT_TOP_ONLY,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.5,
                &mut x,
                &mut y
            ),
            0
        );

        // The lower-only layout makes the whole drawable the touch surface.
        assert_eq!(
            zk_present_touch_map(
                320,
                240,
                ZK_LAYOUT_BOTTOM_ONLY,
                ZK_ORIENTATION_NORTH,
                0.0,
                0.0,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (0, 0));
        assert_eq!(
            zk_present_touch_map(
                320,
                240,
                ZK_LAYOUT_BOTTOM_ONLY,
                ZK_ORIENTATION_NORTH,
                1.0,
                1.0,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (320, 240));
    }

    #[test]
    fn touch_map_finds_the_round_three_layouts_lower_screens() {
        let mut x = 0u16;
        let mut y = 0u16;

        // 578x240 is the hybrid arrangement: the lower screen is the small one
        // at the bottom of the right column, under the small top screen.
        assert_eq!(
            zk_present_touch_map(
                578,
                240,
                ZK_LAYOUT_HYBRID,
                ZK_ORIENTATION_NORTH,
                0.845847,
                0.722222,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the small lower screen");
        // The small top screen above it and the big top screen beside it are
        // not touch surfaces.
        assert_eq!(
            zk_present_touch_map(
                578,
                240,
                ZK_LAYOUT_HYBRID,
                ZK_ORIENTATION_NORTH,
                0.845847,
                0.2,
                &mut x,
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_touch_map(
                578,
                240,
                ZK_LAYOUT_HYBRID,
                ZK_ORIENTATION_NORTH,
                0.3,
                0.5,
                &mut x,
                &mut y
            ),
            0
        );

        // The large top right arrangement's small lower screen is at the top
        // right of the drawable.
        assert_eq!(
            zk_present_touch_map(
                543,
                240,
                ZK_LAYOUT_LARGE_TOP_RIGHT,
                ZK_ORIENTATION_NORTH,
                0.868324,
                0.222222,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the small lower screen");

        // The portrait top full width arrangement puts the lower screen across
        // the bottom of the drawable.
        assert_eq!(
            zk_present_touch_map(
                400,
                540,
                ZK_LAYOUT_TOP_FULL_WIDTH,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.722222,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the full width lower screen");
    }

    #[test]
    fn custom_touch_map_follows_the_lower_rectangle() {
        let mut x = 0u16;
        let mut y = 0u16;

        // an upper screen across the top half and a lower one at the bottom
        // right; the black area beside them is not a touch surface
        fn map(drawable_w: u32, drawable_h: u32, x: f32, y: f32, out: (&mut u16, &mut u16)) -> i32 {
            zk_present_custom_touch_map(
                drawable_w,
                drawable_h,
                0.0,
                0.0,
                1.0,
                0.5,
                0.5,
                0.5,
                0.5,
                0.5,
                x,
                y,
                ZK_ORIENTATION_NORTH,
                out.0,
                out.1,
            )
        }
        assert_eq!(map(1000, 500, 0.75, 0.75, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (160, 120), "the middle of the lower screen");
        // the upper screen and the black area beside the lower one are not
        assert_eq!(map(1000, 500, 0.5, 0.25, (&mut x, &mut y)), 0);
        assert_eq!(map(1000, 500, 0.25, 0.75, (&mut x, &mut y)), 0);
        // the lower rectangle's corners map to the touch panel's
        assert_eq!(map(1000, 500, 0.5, 0.5, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (0, 0));
        assert_eq!(map(1000, 500, 1.0, 1.0, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (320, 240));
        // a differently sized drawable maps the same normalised point the same
        assert_eq!(map(500, 250, 0.75, 0.75, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (160, 120));
        // the preset touch map leaves the custom layout to its own helper
        assert_eq!(
            zk_present_touch_map(
                1000,
                500,
                ZK_LAYOUT_CUSTOM,
                ZK_ORIENTATION_NORTH,
                0.75,
                0.75,
                &mut x,
                &mut y
            ),
            0
        );
    }

    #[test]
    fn custom_touch_map_undoes_the_custom_rotation() {
        let mut x = 0u16;
        let mut y = 0u16;

        // the lower rectangle covers the layer, and the touch sits at
        // (0.75, 0.25) of it: the presenter turns the picture clockwise by the
        // custom rotation, so the console's own pixel turns back the other way
        fn map(rotation: u32, out: (&mut u16, &mut u16)) -> i32 {
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0, 0.75, 0.25, rotation, out.0,
                out.1,
            )
        }
        assert_eq!(map(ZK_ORIENTATION_NORTH, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (240, 60), "upright keeps the rectangle's own pixel");
        assert_eq!(map(ZK_ORIENTATION_SOUTH, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (80, 180), "upside down turns the point 180");
        assert_eq!(map(ZK_ORIENTATION_EAST, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (80, 60), "a quarter turn clockwise");
        assert_eq!(map(ZK_ORIENTATION_WEST, (&mut x, &mut y)), 1);
        assert_eq!((x, y), (240, 180), "the other quarter turn");
        // outside the lower rectangle is outside whatever the rotation says
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.1, 0.1,
                ZK_ORIENTATION_EAST, &mut x, &mut y
            ),
            0
        );
        // an unknown rotation is rejected like a missing argument
        assert_eq!(map(99, (&mut x, &mut y)), 0);
    }

    #[test]
    fn custom_touch_map_and_viewports_reject_bad_arguments() {
        let mut x = 0u16;
        let mut y = 0u16;
        let north = ZK_ORIENTATION_NORTH;

        // no layer, no place to map into
        assert_eq!(
            zk_present_custom_touch_map(
                0, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.5, 0.5, 0.25, 0.25, north, &mut x,
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.5, 0.5, 0.25, 0.25, north, &mut x,
                &mut y
            ),
            0
        );
        // missing outputs
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.5, 0.5, 0.25, 0.25, north,
                ptr::null_mut(), &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.5, 0.5, 0.25, 0.25, north, &mut x,
                ptr::null_mut()
            ),
            0
        );
        // a rectangle w/ no size, or off the layer, is not a place
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.5, 0.25, 0.25, north, &mut x,
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.5, 0.0, 0.6, 0.5, 0.25, 0.25, north, &mut x,
                &mut y
            ),
            0
        );
        // an unknown rotation is no mapping either
        assert_eq!(
            zk_present_custom_touch_map(
                1000, 500, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.5, 0.5, 0.25, 0.25, 99, &mut x,
                &mut y
            ),
            0
        );

        // the viewport setter takes the same rectangles, and a NULL presenter
        // is the error before they are looked at
        assert_eq!(
            zk_presenter_set_custom_viewports(ptr::null_mut(), 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            -1
        );
        // the checks come before the presenter is touched, so a dangling
        // pointer is safe to pass here
        crate::clear_last_error();
        assert_eq!(
            zk_presenter_set_custom_viewports(dangling_view(), 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            0
        );
        let message = last_error_text().expect("bad viewports must set an error");
        assert!(message.contains("two rectangles"), "unexpected: {message}");
        assert_eq!(
            zk_presenter_set_custom_viewports(dangling_view(), 0.0, 0.0, 1.0, 1.0, 0.5, 0.0, 0.6, 1.0),
            0
        );
        assert_eq!(
            zk_presenter_set_custom_viewports(dangling_view(), 0.0, 0.0, f32::NAN, 1.0, 0.0, 0.0, 1.0, 1.0),
            0
        );
        assert_eq!(
            zk_presenter_set_custom_viewports(dangling_view(), 0.0, 0.0, 1.0, 1.0, -0.1, 0.0, 1.0, 1.0),
            0
        );
    }

    #[test]
    fn touch_map_undoes_the_screen_rotation() {
        let mut x = 0u16;
        let mut y = 0u16;

        // The console arrangement turned a quarter turn is the 480x400
        // landscape layout: the lower screen is the left column, below the
        // upper one's turned column.
        assert_eq!(
            zk_present_touch_map(
                480,
                400,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_EAST,
                0.25,
                0.5,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120), "the middle of the turned lower screen");
        // The upper screen's column is still not a touch surface.
        assert_eq!(
            zk_present_touch_map(
                480,
                400,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_EAST,
                0.75,
                0.5,
                &mut x,
                &mut y
            ),
            0
        );
        // The turned lower screen's top-left corner in viewport space is the
        // lower screen's bottom-left pixel.
        assert_eq!(
            zk_present_touch_map(
                480,
                400,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_EAST,
                0.0,
                0.1,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (0, 240));

        // The other quarter turn puts the lower screen in the right column and
        // turns the pixels the other way.
        assert_eq!(
            zk_present_touch_map(
                480,
                400,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_WEST,
                0.75,
                0.5,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120));
        assert_eq!(
            zk_present_touch_map(
                480,
                400,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_WEST,
                0.25,
                0.5,
                &mut x,
                &mut y
            ),
            0
        );

        // Upside down: the console arrangement keeps its shape but the touch
        // position is mirrored both ways.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_SOUTH,
                0.5,
                0.25,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120));
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                ZK_LAYOUT_STACKED,
                ZK_ORIENTATION_SOUTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            0
        );

        // Side by side turned is two rows; the lower screen is the bottom row.
        assert_eq!(
            zk_present_touch_map(
                240,
                720,
                ZK_LAYOUT_SIDE_BY_SIDE,
                ZK_ORIENTATION_EAST,
                0.5,
                560.0 / 720.0,
                &mut x,
                &mut y
            ),
            1
        );
        assert_eq!((x, y), (160, 120));
        assert_eq!(
            zk_present_touch_map(
                240,
                720,
                ZK_LAYOUT_SIDE_BY_SIDE,
                ZK_ORIENTATION_EAST,
                0.5,
                0.25,
                &mut x,
                &mut y
            ),
            0
        );

        // Unknown numbers are rejected like a missing argument.
        assert_eq!(
            zk_present_touch_map(
                400,
                480,
                99,
                ZK_ORIENTATION_NORTH,
                0.5,
                0.75,
                &mut x,
                &mut y
            ),
            0
        );
        assert_eq!(
            zk_present_touch_map(400, 480, ZK_LAYOUT_STACKED, 99, 0.5, 0.75, &mut x, &mut y),
            0
        );
    }
}
