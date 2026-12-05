# 3GX support status

The 3GX path is wired into the iOS runtime on branch `3gx-support`. It is a
partial Luma-compatible loader, not a claim that every existing plugin works.

## How the app finds a plugin

Place a title-specific plugin at:

`Documents/Plugins/<TITLEID>.3gx`

If that file is absent, the app falls back to `Documents/Plugins/default.3gx`,
matching Luma's default-plugin behavior. The app creates the `Plugins`
directory on lookup and attempts to load the selected file after `zk_create`
succeeds and before the first emulated frame. A plugin
failure is logged and the game continues without the plugin. The app currently
passes `is_homebrew = false`.

## Implemented

- Signature-gated conversion of the recognized Nanquitas 3GX v1 ABI into a v2
  container. The converter requires unique legacy startup-loop, SVC and kernel
  initialization signatures, injects the legacy `plg:ldr` glue, and rejects
  unknown or ambiguous binaries without modifying their code.
- 3GX v2/v3 header parsing (including preservation of the exact 32-bit API
  version field), bounds validation, title compatibility checks,
  target-title IDs, metadata, CODE/RODATA/DATA/BSS and built-in data extraction.
- Luma memory-region sizes (2, 5 and 10 MiB), executable allocation sizing
  matching Luma's exact `(header + segments + BSS + 0x1000) & ~0xFFF` formula,
  and 64 KiB physical block alignment.
- Guest mapping for the Luma plugin header at `0x07000000`, plugin entry at
  `0x07000100`, exact `heapVA`/`heapSize` layout, and guest event/reply words.
  The heap begins immediately after Luma's page-rounded executable block;
  the entry trampoline uses a separate 4 KiB allocation.
- Embedded executable-load routine setup matching Luma's first-NOP terminator
  and default `BX LR` slot behavior.
- Bounded ARM/Thumb execution in a separate CPU instance, with a two-page
  temporary code/argument/stack mapping and a 2,000,000-instruction ceiling.
  SVCs fail closed rather than being dispatched into the live game kernel.
- Comparison of the executable-load routine's returned `r0` against the
  header's `exeLoadChecksum`.
- A read-only guest `FSFile` handle for the 3GX built-in-data subfile, passed
  through `PluginHeader.builtinDataFileHandle`.
- A guest startup trampoline in a separate mapped page. It preserves the
  game's entry registers and LR, restores the original first two instructions,
  calls `0x07000100` with their address on the stack, then returns to the
  original game entry at `0x00100000`.
- AOT invalidation after installing the hook and again after the plugin entry
  returns, so changed game functions fall back to Zakuro's interpreter.
- `plg:ldr` HLE commands 2–14, including loader state, load parameters,
  version (reported as Luma `SYSTEM_VERSION(1, 0, 3)`), arbiter handle, plugin
  path, swap/executable callback registration storage and the official
  ClearPluginLoadParameters command. `DisplayMenu`
  returns Luma's mapped read/write descriptor shape; menu/message commands do
  not display app UI.
- The new service state has a serde default so older save states can omit it.

## Known limitations

- V1 conversion currently covers the recognized Nanquitas/CTRPF legacy ABI
  signature set only; other V1 compiler/runtime variants are rejected safely.
  The supplied CTRPF Blank Template sample matches the three required code
  signatures, but its runtime behavior has not yet been verified on-device.
- Plugins that require an external executable-load callback are rejected.
- Registered swap save/load callbacks are stored but are not invoked yet.
- Menu/message IPC is acknowledged with a default/no-op response; no app UI is
  shown for plugin menus or messages.
- Event/reply memory and an AddressArbiter handle are provided, but the full
  Luma lifecycle event/callback dispatch contract is not complete.
- The plugin's own ARM code runs in the interpreter. There is no JIT and no
  runtime AOT compilation for 3GX code. Performance depends on the plugin.
- Plugins that depend on unsupported SVCs, swap behavior, external callbacks,
  or unimplemented Luma extensions may fail even if their file parses.
- This is not yet verified against a representative real-plugin test set.

## Validation and build status

No Rust build, IPA build, simulator run or device test was run for these changes.
The patch files are applied by the existing `scripts/lib/zakuro-patches.sh`
glob during the normal Zakuro build. No new workflow was added, and
`GamePack.dylib` was not changed.
