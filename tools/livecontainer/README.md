# LiveContainer external GamePacks

This is the no-per-game-IPA path for the 3ds2apple iOS shell. The app still needs
one base IPA built from this branch because its executable exports
`zk_register_gamepack`. After that, each game's AOT dylib can be added to
LiveContainer without rebuilding or reinstalling the IPA.

## Build GamePackLoader.dylib

On macOS with Xcode command-line tools:

```sh
bash scripts/build-livecontainer-tweak.sh
```

Output:

```
build/livecontainer/GamePackLoader.dylib
```

The build is arm64 for iOS 16.0+ and has no third-party dependencies.

## Install in LiveContainer

1. Build and install the 3ds2apple base IPA from this branch. The
   `OTHER_LDFLAGS` in `ios/app/project.yml` are required; they force
   `zk_register_gamepack` out of the static Zakuro archive and export it from
   the app executable.
2. In LiveContainer, open the **app-specific Tweak folder** for 3ds2apple.
3. Import `GamePackLoader.dylib` into the root of that folder and leave it
   enabled.
4. Import each per-title GamePack into the same app-specific Tweak folder. The
   filename must be `GamePack-<16-digit-TITLEID>.dylib`.
5. In LiveContainer's Tweak list, switch each GamePack file **off**. This
   renames it to `.dylib.disabled`, preventing TweakLoader from loading it as
   an ordinary tweak.
6. Use LiveContainer's **Sign** action for the app-specific Tweak folder so
   both enabled and disabled dylibs are signed. If the Sign action is absent,
   configure a signing certificate in LiveContainer first.
7. Fully quit and reopen 3ds2apple through LiveContainer.

Expected layout:

```
<App-specific Tweak folder>/
  GamePackLoader.dylib
  GamePack-0004000000055E00.dylib.disabled
  GamePack-0004000000055E01.dylib.disabled
```

The title ID in the filename must match the title ID in GameCatalog.json. The
catalog's `packFile` entry still identifies that the game has AOT code; the
loader falls back to the external LiveContainer directory only when the
bundle-relative GamePack is absent. Game data remains in
`Documents/Games/<TITLEID>/` as before.

## Runtime behavior

- LiveContainer loads GamePackLoader as an app-specific Tweak.
- The Swift shell discovers the tweak API with `dlsym(RTLD_DEFAULT, ...)`.
- On game launch, the tweak opens the matching disabled GamePack, validates
  its title ID and ABI, and calls `zk_gamepack_register(1)`.
- The GamePack handle stays loaded for the process lifetime. Zakuro retains
  pointers into the GamePack's static tables, so unloading a successful pack
  would invalidate runtime memory.
- Switching games registers the newly selected pack into Zakuro's single
  active GamePack slot. Previously loaded handles remain resident.

## Important compatibility notes

- This requires a base IPA built with this branch's exported host symbol. An
  older IPA without `zk_register_gamepack` exported cannot use external packs.
- GamePack dylibs must be built for arm64 iOS and the same GamePack ABI (v1).
- Do not enable the individual GamePack files in LiveContainer. Keep their
  `.dylib.disabled` suffix; only GamePackLoader.dylib should be enabled.
- This path loads native code supplied by the user. Only add GamePacks that
  were built from game data you are authorized to use.
