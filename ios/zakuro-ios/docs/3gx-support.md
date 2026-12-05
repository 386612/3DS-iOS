# 3GX support status

This document tracks the implementation boundary for 3GX plugins in the iOS
Zakuro runtime. The current code is a parser, preparation layer, and an
isolated ARM execution primitive; it is not yet an executable plugin loader.

## Implemented on 3gx-support

- Parse the legacy 3GX v2 header and the v3 header.
- Validate metadata strings, target-title arrays, segment ranges, BSS size
  arithmetic, and embedded routine bounds.
- Require CODE, RODATA, and DATA to form the contiguous file image that Luma3DS
  reads from CODE offset.
- Decode the Luma metadata flags: memory-region selection, compatibility,
  self-managed events, swap behavior, private memory, and homebrew permission.
- Check the current title ID and whether homebrew loading is permitted.
- Materialize CODE, RODATA, DATA, BSS size, built-in data, and embedded 32-word
  routines into a `PreparedPlugin`.
- Build the exact embedded loader call frame: `r0=image_start`,
  `r1=image_end`, `r2=args_pointer`; the four built-in arguments are staged
  separately at the caller-provided guest address. Compare the guest routine's
  `r0` return value directly with `exe_load_checksum` (not a host CRC).
- Match Luma3DS's memory-region choices (5, 2, 10, and 5 MiB) and its
  page-rounded executable allocation formula. Luma's `PluginHeader` is 0x100
  bytes; the allocation formula also reserves one 0x1000-byte page.

The public Rust API is in `ios/zakuro-ios/src/plugin.rs`:
`parse_header`, `prepare_plugin`, and `build_staging_image`. The staging
builder creates a zero-filled image with CODE/RODATA/DATA/BSS offsets and the
Luma guest address metadata. It does not set executable permissions or run
the Luma loader routine.

Two core patches are now present:

- `0042-luma-plg-ldr-service.patch` adds the initial `plg:ldr` HLE service.
  It handles loader state/version queries, load-parameter buffers, plugin
  path output, menu-block state, an AddressArbiter handle, and stores guest
  swap/executable-load callback registrations. UI commands remain explicitly
  unsupported, and stored callbacks are not invoked.
- `0043-isolated-plugin-arm-executor.patch` adds
  `zakuro_core::plugin_exec::run_arm_routine`. It runs a bounded ARM/Thumb
  routine using a fresh CPU instance against guest memory, leaving the active
  game's CPU registers, scheduler, kernel thread table, and AOT library alone.
  It passes r0-r3 arguments, returns r0/r1, and fails closed on SVC, undefined
  instruction, breakpoint, halt, or instruction-budget exhaustion.

The executor is only a low-level primitive. The iOS parser now exposes
`build_embedded_executable_load_call` and
`verify_executable_load_checksum` to construct Luma's call registers and
compare the routine's returned value. The helpers are not yet wired into the app's plugin-loading flow. The core
executor now provides `run_embedded_exe_loader`, which temporarily allocates
and maps a two-page scratch area (RX routine page plus RW argument/stack page),
executes with a bounded instruction budget, and unmaps/frees the scratch area
on normal return. The caller must still choose a free guest VA, map the plugin
staging image, pass the call-frame values, and compare the returned `r0` with
the expected checksum. This integration has not been compiled or exercised
against a real plugin. It also rejects SVCs
rather than dispatching them into the live game kernel. Both patches are
applied by the existing patch script; no workflow was added.

## Important format behavior

Luma3DS does not apply a generic ELF relocation table while loading a 3GX.
It reads the contiguous CODE + RODATA + DATA bytes, then calls the plugin's
embedded or externally supplied executable-load routine over that image. The
routine is expected to end with the ARM NOP sentinel within its 32-word slot;
Luma installs it into its loader trampoline and checks the resulting image
against the header's executable-load checksum.

Therefore, extracting the segments and having an isolated ARM interpreter are
not enough to make a plugin runnable. The execution primitive currently uses a
host return sentinel in LR; it does not yet implement Luma's exact trampoline
and checksum contract.

The compatibility field is interpreted from the emulator's point of view:
0 is console-only and rejected, 1 is emulator-only and accepted, and 2 is
console + emulator and accepted. This differs from Luma's own console-side
loader, which rejects the emulator-only value.

## Runtime work still required

1. Connect `build_embedded_executable_load_call` to
   `run_embedded_exe_loader`. The caller must select a free aligned scratch VA,
   map the staging image, pass the built-in arguments and embedded routine,
   then verify the returned `r0` against `exe_load_checksum`. Confirm the
   routine returns through LR. Define external callback resolution separately.
   SVC handling remains disabled until a safe plugin-specific syscall bridge
   exists.
2. Allocate one contiguous guest FCRAM block, map the executable area at
   0x07000000, map the plugin heap at the header-selected heap VA, and construct
   the 0x100-byte Luma PluginHeader. The plugin entry is 0x07000100.
3. Install a guest-side startup trampoline. Luma patches the game's entry at
   0x00100000, saves its first two instructions, runs its loader trampoline,
   calls 0x07000100 with the saved-instruction pointer, then resumes the game.
   An iOS emulator must use guest virtual addresses, not Luma's host physical
   function pointer.
4. After changing game code, invalidate Zakuro's AOT view. The pinned Zakuro
   revision exposes `Library::check(&mut Memory)`, which marks modified
   recompiled functions stale so execution can fall back to the interpreter.
   The ordering and cache behavior still need runtime verification.
5. Complete the Luma `plg:ldr` contract. Menu/message commands need an app UI
   bridge. Registered swap/executable-load callbacks are not invoked yet;
   plugin event/reply words still need to be connected to the arbiter and
   tested with real plugins.
6. Add plugin selection and diagnostics to the iOS app, then test representative
   plugins. Plugin APIs vary, so compatibility cannot be promised for every
   existing 3GX solely from a successful file parse.

## Safety boundary

The parser never executes plugin code. The isolated executor is deliberately
bounded and does not dispatch guest SVCs into the live game kernel, but it
shares guest memory with the caller. It must only be called after the staging
image and stack have been mapped and validated. A malformed plugin must fail
validation before any guest memory is changed; runtime integration still needs
fault accounting, cleanup, and checksum verification.
