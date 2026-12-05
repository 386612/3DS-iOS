# 3GX support status

This document tracks the implementation boundary for 3GX plugins in the iOS
Zakuro runtime. The current code is a parser and preparation layer, not an
executable plugin loader.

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
- Match Luma3DS's memory-region choices (5, 2, 10, and 5 MiB) and its
  page-rounded executable allocation formula. Luma's `PluginHeader` is 0x100
  bytes; the allocation formula also reserves one 0x1000-byte page.

The public Rust API is in `ios/zakuro-ios/src/plugin.rs`:
`parse_header`, `prepare_plugin`, and `build_staging_image`. The staging
builder creates a zero-filled image with CODE/RODATA/DATA/BSS offsets and the
Luma guest address metadata. It intentionally does not set executable
permissions: the Luma custom executable-load ARM routine must still run in a
controlled guest context and its checksum must be verified before execution.
An initial `plg:ldr` HLE patch is also present in
`ios/zakuro-ios/patches/0042-luma-plg-ldr-service.patch`. It routes the service
and implements loader state/version queries, load-parameter buffers, plugin
path output, menu-block state, a real kernel AddressArbiter handle, and storage
of the guest swap/executable-load callback addresses and argument blocks.
The patch is applied to the pinned Zakuro checkout by the existing build
script; no workflow was added.

## Important format behavior

Luma3DS does not apply a generic ELF relocation table while loading a 3GX.
It reads the contiguous CODE + RODATA + DATA bytes, then calls the plugin's
embedded or externally supplied executable-load routine over that image. The
routine is expected to end with the ARM NOP sentinel within its 32-word slot;
Luma installs it into its loader trampoline and checks the resulting image
against the header's executable-load checksum.

Therefore, extracting the segments is not enough to make a plugin runnable.
The current preparation API deliberately does not execute this ARM routine or
claim that the checksum has been verified.

The compatibility field is interpreted from the emulator's point of view:
0 is console-only and rejected, 1 is emulator-only and accepted, and 2 is
console + emulator and accepted. This differs from Luma's own console-side
loader, which rejects the emulator-only value.

## Runtime work still required

1. Execute the embedded or externally supplied executable-load routine in a
   controlled guest ARM context and verify the resulting checksum.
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
5. Complete the Luma `plg:ldr` contract. The initial HLE patch handles
   state/version/path queries, returns a real kernel AddressArbiter handle,
   and records swap/executable-load callback registrations. Menu/message
   commands return an explicit unsupported result until an app UI bridge
   exists. Registered callbacks are not invoked yet; plugin event/reply words
   still need to be connected to the arbiter and tested with real plugins.
6. Add plugin selection and diagnostics to the iOS app, then test representative
   plugins. Plugin APIs vary, so compatibility cannot be promised for every
   existing 3GX solely from a successful file parse.

## Safety boundary

No plugin code is executed by the parser. Do not map or call an embedded ARM
routine until the guest execution context, memory lifetime, timeout/fault
handling, and cleanup path are implemented. A malformed plugin must fail
validation before any guest memory is changed.
