<p align="center"><img src="docs/assets/readme-icon.png" width="128" alt="3ds2apple icon"></p>

<h1 align="center">3ds2apple</h1>

<p align="center">
  <a href="README.md">EN</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a>
</p>

<p align="center">
  <a href="#download"><b>Download</b></a> ·
  <a href="https://hfykratos.github.io/3ds2apple/">Website</a> ·
  <a href="https://hfykratos.github.io/3ds2apple/press/">Press kit</a> ·
  <a href="https://github.com/HFYKratos/3ds2apple/releases">Releases</a> ·
  <a href="https://github.com/HFYKratos/3ds2apple/discussions">Discussions</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License: Apache-2.0"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/tag/v0.6.0"><img src="https://img.shields.io/badge/release-v0.6.0-brightgreen" alt="Latest release: v0.6.0"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/latest"><img src="https://img.shields.io/badge/platforms-iOS%2016%2B%20%C2%B7%20Windows%2010%2F11%20%C2%B7%20macOS%2013%2B%20%C2%B7%20Linux%20x86__64-blue" alt="Platforms: iOS 16+, Windows 10/11, macOS 13+, Linux x86_64"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases"><img src="https://img.shields.io/github/downloads/HFYKratos/3ds2apple/total?label=downloads" alt="GitHub downloads"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/HFYKratos/3ds2apple/ci.yml?branch=main&label=CI" alt="CI status"></a>
</p>

**Run your own Nintendo 3DS games natively on iPhone and iPad — AOT-compiled ARM64, Metal via MoltenVK, no CPU JIT and no interpreter fallback.**

## Download

<p align="center">
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-windows-x64.zip"><img src="https://img.shields.io/badge/Download-Windows%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Download the Windows launcher"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-macos-universal.zip"><img src="https://img.shields.io/badge/Download-macOS%20universal-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download the macOS launcher"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-linux-x86_64.tar.gz"><img src="https://img.shields.io/badge/Download-Linux%20x64-FCC624?style=for-the-badge&logo=linux&logoColor=black" alt="Download the Linux launcher"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases"><img src="https://img.shields.io/badge/All%20releases-GitHub-lightgrey?style=for-the-badge&logo=github&logoColor=white" alt="All releases on GitHub"></a>
</p>

<p align="center"><sub><b>Latest stable release: v0.6.0</b> · Windows 10/11 launcher (verified path) · macOS 13+ launcher (developer preview, see <a href="https://github.com/HFYKratos/3ds2apple/issues/1">#1</a>) · Linux x86_64 launcher (verified path; local AOT build included: bundled 3dsrecomp + LLVM/LLD 23.1.7) · the iOS app is composed, signed and installed by the launcher with your own Apple ID, so there is no separate iOS download.</sub></p>

<p align="center">
  <img src="docs/assets/hero.png" width="880" alt="3ds2apple hero image: the app on iPhone and the Windows, macOS and Linux launchers, on a dark grid background.">
</p>

> [!NOTE]
> 3ds2apple is free and open source (Apache-2.0). The launchers and the iOS app ship no games, keys or BIOS: you build your own library from decrypted ROMs that you own and dump yourself.

## 30-second explainer

3ds2apple is a native port pipeline for your own Nintendo 3DS games, not an emulator app. Import a decrypted ROM you dumped yourself into the Windows, macOS or Linux launcher: 3dsrecomp translates the 3DS code to C, a local LLVM or Apple clang toolchain (or the Linux launcher's bundled 3dsrecomp + LLVM/LLD 23.1.7) builds one ARM64 `GamePack` per title, and the launcher composes a ROM-free base IPA, signs and installs it with your own Apple ID, then pushes only the game data (`GameRom.cci` + `GameInfo.json`) into the app's Documents folder. On the phone, the Zakuro HLE runtime executes that native code directly and MoltenVK turns the PICA200 GPU calls into Metal. One app holds the whole library: the Settings menu covers the emulated console's profile, graphics, cameras and gamepad mapping, and the pause menu covers screen layouts, controls, save states and diagnostics. The same build can be exported as a portable .32a package or as an unsigned single-game IPA that can optionally carry your own decrypted update/DLC data. No games, keys or BIOS are included — bring your own.

## Demo

<p align="center">
  <img src="docs/assets/demo.gif" width="720" alt="synthetic preview loop: the iPhone game view with touch controls, the three launchers, grouped Settings, and the Metal path.">
</p>

<p align="center"><sub>Synthetic preview and current captures, no game data: iPhone game view with touch controls, the Windows/macOS/Linux launchers, grouped Settings and the Metal path.</sub></p>


## Features at a glance

<table>
  <tr>
    <td align="center" width="25%">⚡<br><b>Native AOT, not emulation</b><br><sub>Every game is recompiled to ARM64 before it runs. No CPU JIT, no interpreter fallback on the shipping path.</sub></td>
    <td align="center" width="25%">📚<br><b>One app, your whole library</b><br><sub>Each selected title is a GamePack inside one signed app; pushed game data survives updates, and multi-GB ROMs are streamed through a windowed cache instead of being mapped whole.</sub></td>
    <td align="center" width="25%">🎮<br><b>Full New 3DS controls</b><br><sub>D-pad, A/B/X/Y, L/R, ZL/ZR, Start/Select, a real analog Circle Pad and the C-stick; editable Fast-forward, Quick save, Quick load and Swap screens buttons; the default layout follows two Delta reference skins (ModernFS portrait, ModernHybrid landscape) with the Settings button always visible in the skins' HOME slot; import your own .deltaskin / .manicskin packages to drive the pad, optionally with their artwork and screen layout; MFi, Xbox and DualSense controllers.</sub></td>
    <td align="center" width="25%">🧭<br><b>6 + 3 layouts, all on the GPU</b><br><sub>Six landscape and three portrait presets plus custom rectangles — all drawn by the GPU presenter with zero per-frame readback; rotation and screen swap included, plus six experimental renderer optimisation switches.</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">✏️<br><b>Edit controls in-game</b><br><sub>Pause, drag controls over the picture and tap Done; per-button visibility, 10%–200% size and opacity.</sub></td>
    <td align="center" width="25%">💾<br><b>Saves and save states</b><br><sub>Battery saves in the app container, three instant save-state slots per game, save export and import in the Save Manager, and your own Citra/Azahar cheat code files with a per-code switch.</sub></td>
    <td align="center" width="25%">⏩<br><b>Fast-forward, performance overlay and HUD</b><br><sub>A 2x Fast-forward toggle, editable Quick save and Quick load, an optional performance overlay at the top edge of the picture (frame rate, frame time, speed, app and available memory, one of six places, switchable lines and an optional background), the system Metal HUD (off by default) and one-tap diagnostics export.</sub></td>
    <td align="center" width="25%">🖥️<br><b>Windows, macOS and Linux launchers</b><br><sub>Import → build → sign → install → push from one window. The Windows and Linux launchers are verified: Windows deploys incrementally without touching game data, and the Linux launcher shares the same UI, builds GamePacks locally with its bundled 3dsrecomp + LLVM/LLD 23.1.7 toolchain (or reuses an imported .32a build cache), and signs/installs with its bundled plumesign-linux. One Export dialog on a built game writes either a Finished build package (.32a) or a Ready-to-sign package (unsigned, self-contained single-game IPA); both formats can optionally carry the game's decrypted update/DLC data — the .32a as schema-v2 payloads and the single-game IPA embedded in the signed app. Import takes ROMs, decrypted CIAs, a decrypted update CIA, a decrypted DLC CIA and per-game PNG texture packs, and brings a .32a package back; the Settings page holds the advanced AOT build options.</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">🛡️<br><b>Safe launcher updates</b><br><sub>All three launchers check GitHub Releases on a Stable or Prerelease channel, compare versions and skip one if you want; the platform package is downloaded, its declared size and SHA-256 are verified, and the update is staged for a detached restart helper that never replaces the running binary and keeps the previous version for rollback. Offline, rate-limited or checksum-failure states are a clear message and never block the launcher.</sub></td>
    <td align="center" width="25%">🧩<br><b>Game updates stay AOT-only</b><br><sub>A decrypted game update is rebuilt to AOT for its base title; the launchers refuse to enable an update whose AOT build is missing or failed, restore the previous GamePack on failure and show the AOT state on the library card, so the phone never falls back to an interpreter. A card for a game that has not been built yet says Deploy builds it automatically and that building early lets you export the GamePack and IPA. An update can also travel inside a .32a or a single-game IPA, but only when the packaged GamePack was built from it.</sub></td>
    <td align="center" width="25%">🔍<br><b>Texture pack coverage</b><br><sub>Every imported pack gets a coverage report — distinct pictures, duplicates, odd formats, mapping and flip issues, miss reasons and a hit-rate warning — expandable per game from the card's right-click menu. A runtime schema-1 coverage report can be parsed and merged into the same details, and the report never blocks an import.</sub></td>
    <td align="center" width="25%">📀<br><b>DLC, data-only</b><br><sub>Import a decrypted DLC CIA for a game you own, link it to its base title and push it with the game data, or carry it inside a .32a build package / embed it in a single-game IPA so it travels with the build; the app's Game data page lists base, update and DLC with the runtime's attach status and shows embedded data as its own bundled group. DLC is loaded as data only — never executed, never interpreted.</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">🎛️<br><b>Console profile and cameras</b><br><sub>The System page sets the region the game sees (Auto from its product code, or JPN/USA/EUR/AUS/CHN/KOR/TWN), a searchable country/region list, one of 12 languages, the birthday the console reports and a device or simulated clock. Each of the three cameras can show its own picture, this device's camera live, or a blank frame; the System page also has a New 3DS mode, and the log can flush after every message.</sub></td>
    <td align="center" width="25%">🖼️<br><b>Graphics you control</b><br><sub>Internal resolution from Auto (screen size) and Native 400×240 up to 8x (applies while paused; change it from the in-game Settings without restarting the game), texture sampling by the game, nearest or linear, right-eye rendering off, a custom-textures page with per-game enable switches and the disk shader cache.</sub></td>
    <td align="center" width="25%">🧭<br><b>Layout and in-game menu</b><br><sub>The Large landscape layout can place the small screen in eight positions, portrait layouts are one tap from the in-game menu and clockwise rotation is a switch; Settings → Layout leads with Screen direction and the in-game Landscape screen layout page is the same six-choice radio list. Screen aspect is gone; Integer scaling stays.</sub></td>
    <td align="center" width="25%">🎮<br><b>Every input mapped</b><br><sub>Auto-Map applies the standard controller layout, or bind each button, Circle Pad, C-stick and D-pad direction yourself; record hotkeys for swap screens, close game, pause/resume, quick save/load and Turbo, and choose the buttons the Combo Button triggers.</sub></td>
  </tr>
</table>

## Screen layouts: six landscape, three portrait

**Settings → Layout** lists, in order: **Screen direction** (Auto / Portrait / Landscape), **Landscape screen layout**, **Rotate screen clockwise** (the same switch the in-game menu uses), **Portrait screen layout**, **Small screen position**, **Landscape custom layout** and **Portrait custom layout**. The in-game menu's **Landscape screen layout** page shows the same six landscape options as a radio list (the same stored value, no resolution row), and **Portrait screen layout** is its own page. **Swap screens** is no longer on the Layout page but stays in the in-game menu, hotkeys and per-app overrides. **Skin management** is its own top-level Settings category, next to Camera and Gamepad.

- **Landscape screen layout (6):** Large screen · Single screen · Side by side · Hybrid · Original · Custom layout.
- **Portrait screen layout (3):** Default · Original · Custom layout.

**Hybrid** shows one large top screen with two small screens stacked beside it; the portrait **Default** places the top screen full width above the bottom screen.

In landscape the picture box is top-aligned: **Large screen**, **Side by side** and **Hybrid** sit flush to the top edge (the black band above the screens is gone), still horizontally centred with their aspect ratio and integer scaling unchanged.

**Large screen** also takes a **Small screen position**: top right, middle right, bottom right (the shipped default), top left, middle left, bottom left, top or bottom. The large screen keeps its size and the small screen moves to that place, so the default looks like the old arrangement while the other seven free the corner for the picture. Only the Large landscape layout uses this place.

All preset arrangements are drawn by the GPU presenter — the Metal path with zero per-frame screen readback. **Custom layout** places each screen at its own rectangle: edit X/Y/width/height percentages with a live preview under the fields, or drag the screens; custom layouts are drawn by the GPU presenter too (arbitrary rectangles, rotation and top/bottom screen swap), so nothing falls back to a slower readback path. A custom layout still applies from the next game load.

**Screen direction** sets Auto, Portrait or Landscape, and **Rotate screen clockwise** turns the picture inside its area; both apply immediately and are shared with the in-game menu. **Internal resolution** lives in Settings → Graphics and is Auto (screen size), Native (400×240) or 2x–8x; a change applies while the game is paused, so no app restart is needed. **Integer scaling** remains a Settings → Graphics option for preset layouts; the old **Screen aspect** (Fit / 4:3 / Stretch) setting is gone and the renderer is still chosen automatically.

## Renderer optimisations (experimental)

**Settings → Graphics → Renderer optimisations** has six experimental switches that change how the hardware (Vulkan/MoltenVK) renderer draws. All six ship **off**, and each one is read once when the renderer builds its device for a game load, so a change applies only after force-quitting and relaunching the app.

- **Equivalent draw skipping** — skip equivalent draws that cannot change either buffer.
- **Duplicate capture skipping** — skip repeated screen captures that nothing drew into.
- **Render pass merging** — merge depth-less draws into a pass that already has a depth buffer.
- **Fast image clears** — clear full-screen images with the image clear commands.
- **Opaque draw sorting** — draw the opaque draws front to back within a batch.
- **Narrow render barriers** — narrow the barrier after a target switch to the attachment stage.

The switches only affect the GPU path: with the software PICA200 renderer they are never read and change nothing. If a game shows graphical differences, switch them off one by one to find the one that causes it; **Reset** returns all six to off. The diagnostics export records which ones were on for the session.

Separate from those six switches, **GPU vertex shading** (Settings → Graphics) is on by default: the vertex stage runs on the GPU, which is the fastest path for heavy scenes, and the picture stays the same. It is read once when a game loads, so restart the app to apply a change, and it can be turned off if a game shows graphical differences.

## Controls and the pause menu

The on-screen pad is the complete New 3DS set: D-pad, A/B/X/Y, L/R, ZL/ZR, Start/Select, a real analog Circle Pad and the New 3DS C-stick. The Circle Pad reports true analog values (-1 to 1 per axis, with a small dead zone so a resting finger reads exactly 0) instead of acting as a second D-pad, and the C-stick works the same way. Positions and sizes follow two Delta reference skins (geometry only): **ModernFS** in portrait and **ModernHybrid** in landscape. The skins' HOME slot is a single **Settings** button that opens the in-game menu (the full Settings page is the menu's Global Settings row); the skins' volume keys are intentionally not implemented. Portrait puts the console controls in the black band below the picture (shoulder row, then the main pad; the D-pad is drawn as a single cross — four direction zones, press and slide to change direction — instead of four separate buttons) and Quick save / Quick load in the top corners right under the notch (LOAD left, SAVE right); landscape keeps the previous control geometry with Quick save / Quick load on the left notch side, SAVE in the upper half and LOAD in the lower half, symmetric about the middle of the screen so the landscape Dynamic Island area stays clear. The five controls the skins do not draw — ZL, ZR, the C-stick, Fast-forward and Swap screens — start hidden in both orientations; after enabling them in **Hidden controls** they appear in one starting row across the top of the game (ZL, Fast-forward, C-stick, Swap screens, ZR from left to right) that you can drag anywhere in the edit-layout mode. The system status bar (clock, battery and signal) is hidden while a game runs. The in-game menu uses the same iOS grouped language as Settings, with a single slide-up sheet in portrait, a centred card in landscape, native push/pop sub-pages and the running game's name in the header; its **Landscape screen layout** page is the same six-choice radio list as Settings (there is no resolution row), **Portrait screen layout** opens the portrait page, and **Rotate screen clockwise** is a switch shared with Settings; the **Amiibo** row opens the amiibo page. The **Virtual control options** page scrolls when its content is long.

A hardware controller's left stick feeds the Circle Pad and its right stick feeds the C-stick by default; the **Gamepad** page turns that into an **Auto-Map** switch or a per-input mapping — each button, Circle Pad and C-stick direction, D-pad direction and L/R/ZL/ZR — with a **Bind** sheet that reads *Press or move to make an input*, and **Clear** to unbind. Hotkeys can be bound to Hotkey Enable, swap screens, close game, pause/resume, quick save, quick load, Turbo (toggle), Turbo (hold) and a Combo Button whose triggered buttons are chosen separately. Several fingers can still hold buttons and drag the sticks at the same time.

The in-game menu's **Virtual control options** page is where the pad is customised:

- **Show virtual controls**, **Overlay opacity** (0.15–1.0), **Haptics**, **Deadzone** and **Control appearance** (Standard or High contrast). Turning the pad off hides every virtual control except the **Settings** button, which stays in its HOME-slot place and still opens the in-game menu.
- **On-screen buttons** — the always-shown Settings button (opens the in-game menu), a Fast-forward toggle (2x on/off), Quick save, Quick load and Swap screens; like the console controls the other buttons can be moved, resized and shown or hidden, while Settings can be moved and resized but never hidden.
- **Edit layout** — drag the controls over the paused picture; the centred **Done** saves the current orientation and resumes.
- **Hidden controls** — visibility is per orientation: ZL, ZR, the C-stick, Fast-forward and Swap screens start hidden in both; every control the default skins draw, including the portrait D-pad, starts visible. The Settings button is not listed because it can never be hidden (Adjust size still resizes it), and an older saved set that hid it is cleaned up automatically. An untouched 0.2.0, 0.2.1-beta1 or 0.2.1-beta2 default set migrates once; a customised set is kept.
- **Adjust size** — 10%–200% per button or group, 100% default (global).
- **Adjust opacity** and **Reset**.

Visibility is per orientation (the Hidden controls sheet edits the current one); size and opacity are global, and portrait and landscape positions stay separate. The C-stick needs a game that uses the New 3DS nub, and a shell built with the current runtime (building `scripts/build-zakuro-ios.sh` from source includes it).

## Skin management

**Settings → Skin management** (a top-level category, next to Camera and Gamepad) imports skins you supply yourself: tap **Import skin…** and pick a `.deltaskin` or `.manicskin` package from the Files app. You can also hand a package to the app with **Open in 3ds2apple** (Files, AirDrop or another app): it waits in the import queue, and opening the Skin management page starts the import automatically.

The page has two sections. **Screen directions** has a **Portrait** and a **Landscape** row; **Manage** groups **Import skin…** and **Delete installed skins**. The Portrait/Landscape pages are a pure visual gallery: a large preview card for **Built-in** (the app's own screen arrangement) and one for every installed package, with no names, identifiers, badges or descriptions. Tap a card to use it in that direction; the current choice gets an accent border and a checkmark. A package without a layout for the current direction is dimmed and cannot be selected. **Delete installed skins** lists every package and removes it after confirmation; deleting a package also clears the portrait/landscape references that pointed at it.

The desktop launcher can also push packages into **Documents/Skin Imports/**: the app creates the folder at launch, imports every `.manicskin`/`.deltaskin` found there (at launch and whenever the Skin management page opens), and deletes the source file after a successful import; a failed file stays in the folder and its error is logged. Opening `3ds2apple://settings/skin` (for example after a launcher push) jumps straight to this page.

- **Control layout** — with a skin selected, its control positions and sizes become the pad for that direction, and the skin's own hit areas drive the input. A control the skin declares without artwork draws nothing (the skin's background art owns its look); the app's vector buttons are only an optional fallback for controls the skin does not declare at all (off by default). If you never changed which controls are shown, activating a skin for the first time hides the app controls the skin covers.
- **Skin artwork** — a selected skin always renders its full look: the skin's background is drawn around the picture (a normal skin punches the two screens out at the skin's outputFrame, a translucent overlay skin keeps its own alpha), the game picture is stretched exactly to that outputFrame (an aspect mismatch is only reported, never corrected), and the skin's PDF/PNG control artwork draws in its normal and selected states, with the thumbstick knob travelling from its visible content. The ManicEMU switch fields (spring, self-retracting, sound), the D-pad direction names and the skin's button sounds play automatically. The skin's look owns the game view: selecting a skin turns the app's **Show virtual controls** switch off, and a control the skin does not declare has no app button. Screen rotation, screen swapping and custom screen layouts are unavailable while a skin drives the look — your layout settings are kept and apply when no skin is selected — and screen aspect and integer scaling are ignored. To move or resize the default controls, turn **Show virtual controls** back on first: the shipped default controls appear as one centred cluster, and turning it off again restores the auto-hidden state. Touch hits use the lower screen's outputFrame.
- **Your own files, on your device** — the app includes no skins, downloads none and shares none. Imported packages stay in the app's data container (excluded from iCloud backup) and are validated on import (ZIP safety, `info.json` schema, a 64 MiB package / 128 MiB unpacked / 256-entry limit, and at most 50 installed skins). The list shows which devices a skin covers, a skin with no layout for a direction cannot be enabled for it, a skin item that covers a screen does not take touch input away from it, and unsupported or unknown skin inputs are ignored and listed in the import notes. Make sure you have the right to use any skin you import.

- **Skin animation, debug frames and windowed play** — ManicSkin switch controls play their spring animation (self-retracting switches stay on only while pressed) and the skin's root `sound.caf` plays on press; Setting `info.json` `debug=true` can still overlay the item hit frames, while the Virtual control options page no longer has a skin row or a debug switch. iPad Split View, Slide Over and Stage Manager use the skin's splitView representation when present, skin rendering and the app's screen presets share one window-sized stage that stays edge-to-edge on a full screen and inside a split window, and a skin's declared screen filters apply on the readback rendering path (the GPU presenter logs them as unsupported).

## Texture packs

Right-click a Library card (on macOS, the same context menu) for texture-pack, game-update and DLC actions; the card itself keeps **Build**, **Export** and **Remove**. **Import texture…** is a single entry point: choose a folder or a `.zip`, then the native picker. Before anything is written the launcher validates the source — file type and import limits, at least one colour PNG with a valid signature, safe ZIP paths and a parseable `pack.json` — so a bad pack fails with a clear message and the previous pack stays. A validated pack is stored per game and pushed with the game data; the same menu also offers **Remove texture pack**, **Re-push textures** and **Coverage details**. The app loads packs by default and only colour PNGs are supported (DDS/KTX and normal maps are ignored); HD-upscaled pictures are downsampled to the original texture size to keep memory bounded, and a pack only replaces the textures its hashes actually match. Packs are your own local data: nothing is bundled or downloaded, they never enter the signed IPA, and only use a pack you have the right to use.

The Library card shows a loaded pack as a positive status row — name, PNG count and size — and the **coverage** report lives in the card's context menu: how many pictures the pack carries, duplicate files, DDS/KTX or other formats that will be ignored, oversized names and `pack.json` mapping/flip issues, plus a per-game hit-rate line (`Coverage: needs attention · 2 pictures …` or `… 85.5% hit`). **Coverage details** expands the health, picture/duplicate/flip counts, the runtime's matched/lookups numbers, its miss reasons, the pack issues and the issue codes. A runtime schema-1 coverage report can be parsed and merged into the same numbers. Coverage is advisory: it never rejects an import and does not change which textures are replaced; the existing fallbacks, the HD A4/font policy and the GameInfo texture-pack block are unchanged.

## Edit layout in-game

Pause any game and open **Virtual control options → Edit layout**: every control has its own hit area, so you drag just the one you grabbed over the paused picture, and the centred **Done** saves the current orientation and resumes. The same card gives per-button visibility, 10%–200% size and opacity, and **Reset** restores the defaults. Portrait and landscape positions are stored separately.

<p align="center"><sub>Synthetic preview and current captures, no game data: iPhone game view with touch controls, the Windows/macOS/Linux launchers, grouped Settings and the Metal path.</sub></p>

## Settings, gamepad and updates

The app's **Settings** page uses the iOS 26/27 inset-grouped language — General, System, Camera, Gamepad, Skin management, Graphics, Layout, Sound, Debug and Other — with two-line descriptions; the in-game menu is built the same way with native push/pop sub-pages. The System and most Graphics/Layout rows are read when a game loads and the pages say **Applies after the game is reloaded**; camera pictures apply from the next load, while the live camera updates in real time. Opening the in-game menu no longer draws a dim black block over the picture — only a transparent tap-outside layer remains.

- **Run speed** — Default and Turbo speed are each 1×–4×, and switching off Run speed limit or Turbo limit removes the cap for true unlimited speed (the heat, battery and audio-muted warnings stay). Fast-forward is the separate 1× / 2× / 4× control.
- **Update channels** — check GitHub on the Stable or Beta channel, manually or in the background (at most once every 24 hours), with a local notification when a new release appears. Each check records the channel, the current and latest version and the result in the app log.
- **System** — the emulated console's own profile: **Region** (Auto from the game's SMDH product code, or JPN / USA / EUR / AUS / CHN / KOR / TWN), **Country / Region** from a searchable 3DS country list (the row shows the current selection, **Automatic** until you pick one), one of 12 **languages**, the **birthday** the console reports (month and day), the **system clock type** — the device clock, or a simulated clock with a fixed date and time — and the **New 3DS mode** switch; these apply after the game is reloaded. The **Font** section has **Import font file** and, once a file is installed, **Uninstall font file**. No font is bundled: without an imported 3DS `shared_font.bin` the console uses the runtime's built-in character set; an imported file overrides it and uninstalling returns to the built-in character set. There is no font-language setting and no console font file is bundled or distributed. The desktop launcher can also import the same `shared_font.bin` with its **Import font…** action, writing it to `Documents/Fonts/shared_font.bin`.
- **Camera** — the inner, outer-left and outer-right cameras each choose a **Camera image source** — **Blank** (the default for all three), a **Picture** from the photo library, or this device's **Camera** live — plus an **Image flip** (none, horizontal, vertical or both). With the live camera each one also picks **Front** or **Back** (the inner camera defaults to front, both outer cameras to back). Camera permission is requested when you pick the live camera, not when the page opens or permanently; denied access leaves that camera blank and links to Settings. The live camera pushes frames at about 12 fps while a game runs and stops when the game closes or the app goes to the background; this device captures one physical camera at a time, so when the inner and an outer camera both use the live camera the back camera wins. Pictures apply from the next game load.
- **Graphics** — **Internal resolution** (Auto / Native 400×240 / 2x–8x; applies while paused — changing it from the in-game Settings takes effect without restarting the game), **Texture sampling** (by the game, or forced Nearest / Linear), **Disable right eye rendering** (3D stays off), **Custom textures** (a submenu of games with an installed replacement pack, each with an enable switch and an empty state), the **disk shader cache** with its clear action, **Integer scaling**, and the six experimental renderer switches. 9x/10x are no longer offered; a stored 9x/10x choice migrates to 8x for stability.
- **Gamepad** — **Auto-Map Controller** for the standard layout, or a **Bind** sheet per button, Circle Pad and C-stick direction, D-pad direction and L/R/ZL/ZR (press or move to record, Clear to unbind), a **Hotkey** for swap screens, close game, pause/resume, quick save, quick load, Turbo (toggle), Turbo (hold) and the **Combo Button**, plus the Combo Button's own button selection.
- **Layout** — **Screen direction** (Auto / Portrait / Landscape), **Landscape screen layout**, **Rotate screen clockwise** (the same switch as the in-game menu), **Portrait screen layout**, **Small screen position**, **Landscape custom layout** and **Portrait custom layout**; **Swap screens** moved off this page but stays in the in-game menu, hotkeys and per-app overrides. Skin management is its own top-level Settings category.
- **Debug** — the AOT state, code coverage and interpreted/fallback counts as before, plus **Flush log after every message**, which writes each session-log line to disk as it is written; the diagnostics export carries the same AOT data, and a title the runtime would interpret is stopped with a red error instead of starting.
- **Per-Application Settings** — per-title-ID overrides for screen rotation, screen swap, Integer scaling, deadzone, control appearance and button mapping.
- **Save Manager and Storage** — the Save Manager covers every game in the library: export the selected game's battery saves as a ZIP, import a ZIP or single save files back, and delete individual files (import and delete are disabled while that game runs). The Storage page shows save-data, legacy game-file, log and pipeline-cache usage and can clear the graphics pipeline cache while no game is running.

## Camera pictures and the device camera

**Settings → Camera** has one group for each emulated camera — **Inner camera**, **Outer left camera** and **Outer right camera**. Every camera starts with **Blank**; its own **Camera image source** can also be a **Picture** picked from the photo library or this device's **Camera** live, with its own **Image flip** (none, horizontal flip, vertical flip or both). With the live camera each one also picks **Front** or **Back** (the inner camera defaults to front and both outer cameras to back). A picture is decoded on the device, flipped and handed to the runtime when the game loads, so a picture change applies from the next load. Camera permission is asked when the live camera is chosen, and only then — there is no standing prompt or status row on the page; a denied permission leaves that camera blank and offers the system Settings shortcut. The live camera starts with the game, shows frames at about 12 fps and stops when the game closes or the app goes to the background. This device captures one physical camera at a time, so if the inner and an outer camera both use the live camera the back camera wins and the other camera sees a blank frame — use a picture for one of them when you need both. The camera picture follows the interface rotation. Nothing is uploaded: pictures and live frames stay on your device.

## Amiibo

The in-game menu's **Amiibo** page serves a **decrypted** 540-byte `.bin` dump of a tag you own — the plaintext output of `amiitool -d`, or wumiibo's identity-only form. Its **Load** button opens the Files picker and only copies the picked `.bin` into `Documents/Amiibo` — it does not apply it; tap a row in the list to load that tag, and **Remove amiibo** stops serving it. There is no explanatory or empty-state text; an error appears only when a copy or load fails. The app does **not** decrypt, does **not** read or look for `keys.bin`, and refuses an encrypted retail dump or any other file with a message asking for a decrypted bin. The runtime serves the loaded tag over the 3DS nfc:u protocol while the game runs, and the game's writes stay in session memory so the dump file is never modified. No amiibo keys, dumps or tag data are shipped, bundled or downloaded — you supply your own decrypted dump.

## Cheat codes

Cheat codes are your own Citra/Azahar text files, not something the app or the launcher ships. The app reads them from `Documents/Cheats/<TITLEID>.txt` (the same 16-hex title ID as the game folder), in the format the desktop tools already use: a `[name]` line, an optional `*citra_enabled` line, then `XXXXXXXX YYYYYYYY` code lines.

- **In-game menu → Cheats** shows the running game's codes and switches them while you play. When the game has no cheat file yet, **Import cheat file** opens the Files picker and copies a UTF-8 `.txt` into `Documents/Cheats/<TITLEID>.txt`; the entries then appear and can be switched on or off while playing.
- **Launcher import.** The game card's right-click menu can also import a validated cheat file (Import cheats… / Remove cheats): it must be named `<TITLEID>.txt`, is validated against the same Citra/Azahar rules, and deploy pushes it to `Documents/Cheats/<TITLEID>.txt`; importing never enables a code.

- **No database is built in.** The app ships no codes and downloads nothing — only the codes you supply are used. The runtime accepts at most 128 cheats, 256 KiB per file and 1024 lines per cheat.
- **Data patches only.** Codes that rewrite the game's own code can slow an AOT build down or need to be switched off; codes that change game data are the supported case. Back up your saves before using codes.

## Portable builds, single-game IPA and build options

The desktop launchers can package a built game and tune how the AOT code is compiled.

A built game has one **Export** action in the Library (disabled until a real AOT GamePack exists; the card says to build first) and the header has one **Import** action. Its picker accepts decrypted ROMs and CIAs (`.3ds` / `.cci` / `.ncch` / `.cxi` / `.cia`, multi-select), `.32a` build packages, a PNG texture pack folder/`.zip` for a game, and a decrypted game-update CIA for an existing game; the launcher dispatches by extension — ROMs/CIAs are read header-only and added to the Library, while a `.32a` goes through the build-package import and its replace-conflict flow. Missing or unsupported files are reported and nothing is imported for them.

- **Export dialog** — **Export** opens an in-window dialog: choose the format — **Finished build package** (`.32a`) or **Ready-to-sign package** (unsigned single-game IPA) — and the destination (a folder for the `.32a`, a save-file path for the IPA; the defaults are `workspace/export/32a` and `workspace/export/ipa`), alongside the warnings (own game data, local only; the IPA is unsigned and needs Sideloadly or AltStore). Both formats are named `<TITLEID>-<English SMDH name><extension>` — no version or `unsigned` suffix — and the success message is just `Exported: <path>`. Nothing is signed, installed or uploaded. When the game has update/DLC data, the dialog also offers **Carry update / DLC data inside the .32a / IPA** (on by default) with a size estimate; the .32a keeps its legacy v1 layout unless payload is carried, and a package with payload can be much larger than a ROM-only one.
- **Finished build package (.32a)** — the Export dialog's **Finished build package** format writes `<TITLEID>-<English SMDH name>.32a` into `<portable data folder>/workspace/export/32a` (or the chosen folder), a ZIP carrying the export manifest, the GamePack, `GameInfo.json`, the SMDH cover and, by default, the user's own game data (the ROM). Update/DLC data can be carried too: the package then uses the **schema-v2 layout**, with the optional `update.cia` and `dlc/<DLC_TITLEID>.cia` at the package root and `manifest.json` recording their identity (title, version, size and SHA-256, plus the update-to-GamePack binding); import restores that data into the launcher workspace so the next Deploy pushes it. A v2 package needs the 0.6 launchers or pack CLI — an older launcher shows a clear update-required message and installs nothing — while a package without update/DLC data keeps the v1 layout and imports on older launchers as before. The .32a container is ZIP32, so the export refuses a package that would exceed 4 GiB. A `.32a` chosen in the header **Import** is validated as a whole package (manifest schema, title ID, pack SHA-256 and Mach-O, every optional payload hash) before it is installed into the launcher workspace, so a build can move to another computer and be deployed or exported again there. An existing title is only replaced after the explicit **Replace** confirmation. After a `.32a` import, the library entry's ROM path is the imported `.32a` file itself; the launcher resolves the ROM packed inside it for later builds, deploys and IPA exports, so the original ROM file does not have to stay next to it. On Windows, a package whose `manifest.json` matches the current build recipe — toolchain, AOT options (O-level/LTO/fast-math), GamePack ABI — also restores its build record, so the import status confirms the **build cache recorded** and the next Deploy reuses the package's GamePack instead of recompiling. A package built with a different recipe/toolchain, without embedded game data, or by an older CLI without the manifest fails safely: the import status explains why and the next Deploy recompiles it. **A .32a can contain your own game data: keep it local, and never upload it or commit it to a repository.**
- **Ready-to-sign package (unsigned single-game IPA)** — the Export dialog's **Ready-to-sign package** format writes `<TITLEID>-<English SMDH name>.ipa` into `<portable data folder>/workspace/export/ipa` (or the chosen save path), an unsigned, self-contained single-game IPA. It composes the shell template with that one GamePack and a single-game `GameCatalog.json`, replaces the app icons with the game's SMDH cover, marks the catalogue to open the game as soon as it is ready, and embeds the user's own game data (the ROM) in the IPA, so the file is roughly ROM + code in size (plus any embedded update/DLC data). After you sign it with Sideloadly or AltStore and install it, the device home screen shows the game's own name (the launcher localizes the app display name from the SMDH titles, with the English name as fallback, instead of 3ds2apple) and opening it goes straight into that game — a single-game build has no library or home page. When the game has update/DLC data, the IPA can embed it in the signed app bundle under `GameData/<TITLEID>/`; the app reads it in place — nothing is copied into Documents — and shows it as **Bundled data (in app)** on the Game data page. Only an update the packaged GamePack was built from can be embedded, and a mismatch is refused at launch with an actionable error; embedding needs the 0.6 shell template the launcher ships. An IPA over 2 GiB shows a warning, and one over 4 GiB is only written after you confirm **Confirm large IPA export**; signing and installing a package that size takes correspondingly longer. If the embedded data fails validation, the app shows a dedicated error screen with **Try again** and **Export logs** instead of falling back to a library. The in-game menu is the same except that a single-game build has no **Close game** or **Per-Application Settings** row. There is no launcher push step. The IPA contains your own game data and must stay local: **never upload it or commit it to a repository**. The launcher neither signs nor uploads it.
- **Advanced build settings** — live in the launcher **Settings** page (the Deploy page no longer has them): the AOT optimisation level (**O1 · Fast build**, **O2 · Recommended (default)**, **O3 · Speed first**, **Oz · Size first**; default **O2**; the hint says O1/O2/O3 favour speed as the number grows — slower builds, usually larger packs — while Oz favours the smallest pack, usually slower than O2/O3), link-time optimisation (default **off**; slower build/link) and fast-math (default **off**; it changes guest floating-point results and is for measurement and experiments only). Each option has its impact text and there is a **Reset**; the defaults reproduce the shipped build; a change applies to the next build and invalidates the affected GamePacks' cache, so those games rebuild instead of reusing a stale pack.
- **Repeat builds (Windows)** — local AOT builds reuse generated-C objects through the `3ds2apple-cc` helper the launcher ships: when the source, toolchain and compile flags are unchanged, a rebuild only recompiles what changed; a missing or broken cache falls back to a real compile and the GamePack output stays identical.
- **Repeat builds (Linux)** — the local AOT cache lives in the launcher's `workspace/cc-cache`; it defaults to a 2048 MB cap with LRU pruning after successful builds (`THREEDS2APPLE_CC_CACHE_MAX_MB` tunes it, 0 removes the cap, and reclaimed entries and bytes are logged) and unusable entries fall back to a real compile. The folder can be deleted at any time.
- **Repeat builds (macOS)** — the macOS launcher caches local-AOT objects in `build/aot-cache/<game>`: a warm build drops from about 5 minutes to about 45 seconds (about 90% less compile time) for roughly 3–4% more on a cold build; `THREEDS2APPLE_CC_CACHE=0` disables it and cache errors fall back to a real compile.
- **Card actions** — **Build now**, **Export** and a red destructive **Remove** (with its confirmation prompt) sit on every card; the row wraps instead of overflowing at the minimum window width.
- **Refresh signing** — the Deploy page on both launchers: re-signs and overwrite-installs the last deployed or exported single-game IPA in place to renew the 7-day free Apple ID signature. Windows uses the bundled Impactor/plumesign; macOS reuses the local Apple Development certificate with the saved entitlements/provisioning profile and overwrite-installs with `devicectl`, so the existing app is updated rather than replaced. It does not rebuild, recompose, add games or update GamePacks (use Deploy for that), and the app's game data and saves stay. Disabled until an IPA exists (deploy or export once first); macOS also needs the last signed shell app, so it may ask for one Deploy first.
- **Launcher updates** — **Settings → Launcher updates** in all three launchers checks GitHub Releases on a **Stable** or **Prerelease** channel, shows the release state, offers **Skip this version** (and clearing it), and keeps a manual **Check now** as well as a background check that never blocks startup. A found update is downloaded for the current platform and its declared size and SHA-256 are verified before the package is staged and re-hashed; **Restart & install** starts a detached helper that waits for the running launcher to exit, moves the staged tree in and relaunches, so the running binary is never replaced. The previous version is kept under `launcher-updates/backup/<version>` and **Rollback** restores it through the same helper. Being offline, hitting the anonymous GitHub rate limit (60 requests per hour) or getting a checksum failure shows a clear status instead of breaking the launcher, and a failed apply rolls back; the check uses GitHub's public API anonymously, with no account or token.

## Decrypted CIA, game updates and DLC

Besides ROMs and `.32a` build packages, the launchers import a **decrypted base-game CIA** (`.cia`), can attach a **decrypted game-update CIA** and **decrypted DLC CIAs** to an existing game, and never decrypt anything themselves. The same decrypted data can also travel inside the build: a `.32a` export can carry it as schema-v2 payloads, and a single-game IPA can embed it in the signed app bundle. The difference is only delivery — pushed data lands in `Documents/Games/` and can be replaced by a later deploy, while packaged data ships with the signed app and is replaced when you install a new build. The card's right-click menu carries the update and DLC actions — **Import update…**, **Replace update…**, **Build update AOT**, **Remove update**, **Import DLC**, **Replace DLC** and **Remove DLC** — and update and DLC imports share one availability rule, so both commands are enabled or greyed together while the launcher is busy.

- **Game updates are rebuilt, never interpreted** — choose **Import update…** from the card's right-click menu: the launcher inspects the update, builds it into the local AOT GamePack for the base title on Windows, macOS and Linux, and pushes it next to the base game as `Documents/Games/<BASE_TITLEID>/update.cia`; the app discovers and loads it automatically on the next launch, and the card switches from the base version to the update's version. Because an update is executable code, it is only enabled when that AOT build succeeded: the launchers refuse an update whose build is missing or failed (no interpreter fallback), back up the previous GamePack before a rebuild and restore it on failure, and the Library card shows the base version (`vX.Y.Z`), switches to the update's version once an update is imported and shows the update's AOT state. An update never becomes a separate game and does not change the base game's data. A game update can also be carried inside a `.32a` or a single-game IPA; because the update's code is already compiled into the AOT GamePack, the package records the update's title, version and SHA-256 and refuses to carry or load an update that does not match that build.
- **DLC is data only** — choose **Import DLC** from the card's right-click menu: a decrypted DLC CIA for a game you own is linked to its base title in the Library (the DLC title ID must match the base game) and pushed to `Documents/Games/<BASE_TITLEID>/dlc/<DLC_TITLEID>.cia`; the card adds a positive DLC count row when DLC is installed; `GameInfo.json` gains an optional DLC block so the app knows what to expect. The app discovers the files before the game launches and hands them to the runtime, and its **Game data** page (a long-press item on the Library card and, when DLC is present, a page in the in-game menu) lists base, update and DLC with title ID, version, size, content count and the runtime's attach status or rejection reason; a rejected DLC never blocks the base game, and the card adds a positive DLC count row only when DLC is installed (no 'none' placeholders). DLC is loaded as data and never executed, so it cannot introduce an interpreter path or run code on the phone. DLC can likewise be carried inside a `.32a` or embedded in a single-game IPA — still data only and independent of the AOT build — and the Game data page lists pushed and bundled DLC separately.
- **Decrypted content only** — encrypted CIAs, encrypted updates and encrypted DLC are rejected with a clear message; only content you decrypted yourself is accepted, nothing is bundled or downloaded, and DLC changes are pushed with the game data on the next deploy.

## Screenshots

**Desktop launchers** — screenshots of the current 0.3.1 launchers: Windows light-theme captures from the official package (synthetic demo entries) and macOS captures from the launcher's headless snapshot renderer; no game art appears.

| Windows launcher | Windows launcher (简体中文) | macOS launcher |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/windows-launcher-library-empty-en.png" width="330" alt="Windows launcher 0.3.1 with an empty synthetic library"> | <img src="docs/assets/screenshots/windows-launcher-library-empty-zh.png" width="330" alt="Windows launcher 0.3.1 with an empty synthetic library (Simplified Chinese UI)"> | <img src="docs/assets/screenshots/macos-launcher-library-empty-dark-en.png" width="330" alt="macOS launcher 0.3.1 with an empty library, dark theme"> |
| Empty library (EN) | 空游戏库（中文） | Empty library (dark) |

| Windows launcher · synthetic demo library | macOS launcher · light theme | macOS launcher · Settings (headless mock capture) |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/windows-launcher-library-en.png" width="330" alt="Windows launcher 0.3.1 Library with the built-in synthetic demo entries"> | <img src="docs/assets/screenshots/macos-launcher-library-empty-light-en.png" width="330" alt="macOS launcher 0.3.1 with an empty library, light theme"> | <img src="docs/assets/screenshots/macos-launcher-settings-dark-en.png" width="330" alt="macOS launcher 0.3.1 Settings in the headless mock mode"> |
| Synthetic demo entries | Empty library (light) | Settings (mock capture) |

**Linux launcher** — headless capture of the 0.3.1 Linux package with the built-in synthetic demo entries; no game data.

| English | 简体中文 |
|:---:|:---:|
| <img src="docs/assets/screenshots/launcher-linux-library-en.png" width="430" alt="Linux launcher 0.3.1 Library with the built-in synthetic demo entries"> | <img src="docs/assets/screenshots/launcher-linux-library-zh.png" width="430" alt="Linux 启动器 0.3.1 游戏库（中文界面，内置合成演示条目）"> |
| Library (EN) | 游戏库（中文） |

**iOS app** — 0.2.1 synthetic previews of the game view and performance overlay, plus 0.3.1 device captures of the Settings pages; no game data.

| Portrait | Landscape |
|:---:|:---:|
| <img src="docs/assets/portrait.png" width="280" alt="0.2.1 synthetic portrait preview with on-screen controls flush to the top edge"> | <img src="docs/assets/landscape.png" width="520" alt="0.2.1 synthetic landscape preview with on-screen controls flush to the top edge"> |
| Portrait controls | Landscape controls |

**Settings (0.3.1 device captures)** — real iPhone screenshots of the app's Settings pages (Simplified Chinese system UI); no game data.

| Settings | System | Layout |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/ios-settings-root.png" width="220" alt="3ds2apple 0.3.1 Settings root on iPhone (Simplified Chinese system UI)"> | <img src="docs/assets/screenshots/ios-settings-system.png" width="220" alt="3ds2apple 0.3.1 System settings page on iPhone"> | <img src="docs/assets/screenshots/ios-settings-layout.png" width="220" alt="3ds2apple 0.3.1 Layout settings page on iPhone"> |
| Global Settings | System | Layout |

## Quick start

**Requirement:** a decrypted 3DS ROM that you own, an iPhone/iPad on iOS 16+ with Developer Mode enabled, a USB cable, and your own Apple ID for signing. No game data is included.

1. **Download the launcher.** Windows 10/11: extract the zip into a writable folder (not `Program Files`) and run `3ds2apple-launcher.exe`; install *Apple Devices* so the phone is reachable over USB. macOS 13+: unzip `3ds2apple-launcher.app` (developer preview; it also needs Xcode 15+, `xcodegen`, a repository checkout and the built tools). Linux x86_64: extract `3ds2apple-<version>-linux-x86_64.tar.gz` into a writable folder; the package is self-contained.
2. **Import and deploy.** Use the header **Import** for your own decrypted `.3ds`/`.cci` (the same picker also accepts a `.32a` build package), select the games and press the single deploy button: the launcher compiles one GamePack per game, composes a ROM-free IPA, signs and installs it with your own Apple ID, then pushes only the game data.
3. **Play.** Open the app on the phone. Deploy again to add or remove games; pushed game data survives reinstalls and updates, and a clean uninstall clears it.

The full walkthrough, including macOS setup and signing limits, is in [Getting started](#getting-started).

## FAQ

### Is 3ds2apple an emulator?

No. It is a native port and recompilation pipeline: each game is translated to C, compiled to ARM64 ahead of time and run directly through the Zakuro HLE runtime. There is no CPU JIT and no interpreter fallback on the shipping path.

### Does every game work?

Compatibility is per game. Some titles may fail to boot or render incorrectly. No compatibility or performance guarantee is made; reports with the 16-hex title ID are welcome.

### Where do I get ROMs, keys or BIOS?

Not from this project. 3ds2apple ships no game data and provides no ROM, BIOS or key download or piracy support. Only decrypted ROMs that you legally own and dump yourself are supported.

### Do I need a Mac?

No. The Windows and Linux launchers build GamePacks locally (Windows ships its own LLVM/LLD toolchain, Linux ships 3dsrecomp + LLVM/LLD 23.1.7) and sign/install with their bundled Impactor/plumesign, so no Mac is needed for either verified path. The macOS launcher is a **developer preview**: it needs macOS 13+, Xcode 15+ with your Apple ID, `xcodegen`, a repository checkout and the built tools, and its real-device install has not been verified by the maintainers yet (issue [#1](https://github.com/HFYKratos/3ds2apple/issues/1)).

### Is there a Linux launcher?

Yes — a Linux x86_64 GUI launcher that reuses the Windows launcher's Avalonia UI and engine. It imports ROMs and `.32a` packages, reuses the build cache of a matching package, signs and overwrite-installs with the bundled official `plumesign-linux` (your Apple ID and 2FA stay in the terminal and plumesign's own store), pushes game data through the bundled `devpush` build and `usbmuxd`, and renews the 7-day signature with **Refresh signing**. It also builds GamePacks locally: its payload bundles 3dsrecomp plus clang/LLD 23.1.7, so a ROM can go straight through compile → compose → sign → install without another computer. Alternatively, import a **Finished build package** (`.32a`) built elsewhere and reuse its GamePack and build cache. See [launcher/linux/README.md](launcher/linux/README.md).

### Is the app on the App Store?

No. The launcher composes and signs the app with your own Apple ID (bundled official Impactor on Windows, Xcode automatic signing on macOS, bundled plumesign-linux on Linux) and installs it over USB. 3ds2apple is not affiliated with or endorsed by Nintendo or Apple.

### Why does the app stop opening after about a week?

A free Apple ID allows 3 apps per device and about 7 days of signing. On Windows, **Refresh signing** on the Deploy page re-signs and overwrite-installs the last IPA (deploy-composed or exported single-game) without rebuilding, and the app's Documents data and saves are kept; on macOS the same **Refresh signing** button re-signs the last IPA with your local Apple Development certificate and also keeps the app's data and saves. Apps installed through SideStore are refreshed by SideStore itself, and a paid developer account removes the limits. Per-game code must stay inside the signed IPA (iOS will not load unsigned dylibs from Documents), so adding or updating a game still needs one overwrite install — game data and saves are preserved.

### Will redeploying erase saves or game data?

Game data lives in `Documents/Games/<TITLEID>/` and saves/save states live in the app container. Pushed data and saves survive reinstalls and updates; a clean uninstall removes them, so back up anything you care about first. Adding or updating a game (including a new GamePack) is one Deploy that overwrite-installs the new IPA: the app itself is not deleted, and its Documents game data, saves and already-pushed data are preserved. **Refresh signing** only renews the signature of the same IPA. Your ROMs on the computer are never touched.

### How does it perform?

On a physical iPhone, **one retail title** run through the Windows launcher path measured about 57-60 fps with AOT 100% and the Metal GPU renderer by the maintainers; that is one title, not a guarantee — compatibility and performance are per game.

### Are custom screen layouts slower than the presets?

No longer. Since 0.1.6 the GPU presenter draws custom layouts too — arbitrary rectangles, rotation and top/bottom screen swap — so they stay on the same zero-readback Metal path as the presets. A custom layout still applies from the next game load.

### Can I move a built game to another computer?

Yes. On the game's Library card choose **Export**, pick the **Finished build package** format and a destination folder, then use the launcher's header **Import** on the other machine (its picker accepts ROMs and `.32a` build packages; choose the `.32a` file), where it can be deployed or exported again. The package carries the GamePack, `GameInfo.json`, the icon and — by default — your own game data, so keep it local: **never upload it or commit it to a repository**. Importing over an existing title requires the explicit **Replace** confirmation and never deletes unrelated files. When the game has update/DLC data, the `.32a` can carry it too (schema v2), so the build stays complete on the other computer; that package needs the 0.6 launcher there, while old v1 `.32a` files keep importing as before. The single-game IPA export is self-contained too — it embeds the one game's data — but it is an unsigned install artifact rather than a launcher build package: sign it and install it on a device, keep it local and never upload or commit it.

### Is the exported single-game IPA signed?

No. In the same **Export** dialog, the **Ready-to-sign package** format writes an unsigned, self-contained single-game IPA: the app icons come from the game's SMDH cover, the user's own game data (the ROM) is embedded, and the installed app takes the game's own localized name with no library page, so once you sign it with Sideloadly or AltStore and install it the app goes straight into that game — no launcher push step; if the data fails validation it shows an error screen with **Try again** instead of a library. You can also embed the game's decrypted update/DLC data: the app then reads it from the signed bundle with no push step, and the Game data page shows a **Bundled data (in app)** group. Embedding needs the 0.6 shell the launcher ships, and a bundled update must be the one the AOT GamePack was built from — otherwise the app refuses to start the game with a clear error instead of running a mismatched build. The file is roughly ROM + code in size (plus any embedded update/DLC data) and contains your own game data, so keep it local: **never upload it or commit it to a repository**. The launcher neither signs nor uploads it.

### Can I use my own texture packs?

Yes, if you have the right to use them. Right-click a Library card and choose **Import texture…**: the single entry point accepts a folder or a `.zip`, validates the source before anything is written (file type and limits, a colour PNG with a valid signature, safe ZIP paths and a parseable `pack.json`) and keeps the previous pack if it fails. The app loads packs by default; DDS/KTX and normal maps are ignored, HD pictures are downsampled to the texture's own size, and only textures the pack's hashes match are replaced. The card shows the loaded pack's name, PNG count and size, and **Coverage details** in the same menu reports distinct pictures, duplicates, odd formats, mapping/flip issues and a hit rate without ever blocking an import. No packs are bundled or downloaded.

### Can I play game updates?

Yes for decrypted updates. Right-click a Library card and choose **Import update…** (or **Replace update…**): the launcher inspects the update, builds it into the base title's local AOT GamePack, pushes it next to the base game and the app loads it automatically. An update is only enabled when that AOT build succeeded — an unbuilt or failed update is refused instead of ever running through an interpreter, and a failed rebuild restores the previous GamePack. The card shows the base version and switches to the update's version once it is imported. You can also carry the update inside a `.32a` or embed it in a single-game IPA — only when the packaged GamePack was built from it. Encrypted updates are rejected and the launchers do not decrypt.

### Can I use my own DLC?

Yes for decrypted DLC that you dumped yourself. Right-click a Library card and choose **Import DLC** (or **Replace DLC**): the launcher links a decrypted DLC CIA to its base title, pushes it with the game data and the app discovers it at launch, with the in-game **Game data** page reporting what the runtime attached. The card adds a positive DLC count row when DLC is installed. You can also carry DLC inside a `.32a` or embed it in a single-game IPA; the Game data page shows bundled data separately from pushed data. DLC is data-only — never executed and never interpreted — and encrypted DLC is rejected; no DLC is bundled or downloaded.

### How large a game can I run?

Large games are no longer limited by mapping the whole ROM: multi-GB ROMs and decrypted CIAs are streamed through a windowed cache. Compatibility is still per game — streaming removes the whole-file memory limit, but the title must still be AOT-compatible.

### How do I add cheat codes?

Put your own Citra/Azahar `.txt` in `Documents/Cheats/<TITLEID>.txt` — import it from the in-game menu's **Cheats** page (**Import cheat file**) or copy it directly in the Files app — and switch codes in the in-game menu's **Cheats** page. Nothing is bundled or downloaded, only data patches are promised, and codes that rewrite the game's code can slow an AOT build down. Back up your saves first.

### Do the experimental renderer optimisations help?

They may. The six switches under **Settings → Graphics → Renderer optimisations** ship off, need an app relaunch to take effect and only change the GPU (Vulkan/MoltenVK) path. Some games may render differently with one of them on; if a game misbehaves after enabling them, turn them off one by one (or use **Reset**) to find the culprit.

### Can I change the console's region, language or clock?

Yes — **Settings → System** sets the console profile the emulated 3DS reports: the region (Auto from the game's own product code, or a fixed JPN / USA / EUR / AUS / CHN / KOR / TWN), a country/region from a searchable list, one of 12 console languages, the birthday, and a device clock or a simulated fixed date and time. These are the emulated console's own values, so they apply after the game is reloaded.

### Can I use my own pictures for the cameras?

Yes. **Settings → Camera** gives the inner, outer-left and outer-right cameras their own **Camera image source**: a picture from the photo library, this device's camera live, or a blank frame, with a per-camera flip and an optional physical camera choice for the live camera. The shipped defaults are Blank for the inner camera and the live front camera for the two outer cameras. A picture applies from the next game load; the live camera asks for camera permission, starts with the game, pushes frames at about 12 fps and stops when the game closes. This device captures one physical camera at a time, so when the inner and an outer camera both use the live camera the back camera wins. Nothing is uploaded.

### Can I use my own amiibo?

Yes, if you dumped and decrypted the tag yourself. The in-game menu's **Amiibo** page lists the decrypted 540-byte `.bin` files in `Documents/Amiibo` (amiitool `-d` plaintext, or wumiibo identity-only): **Load** only copies a picked .bin into that folder (it does not apply it), tap a row to load that tag, and **Remove amiibo** stops serving it. The app does not decrypt, does not read or look for `keys.bin`, and refuses an encrypted retail dump. The runtime serves the tag over 3DS nfc:u while the game runs, and its writes stay in memory so your dump file is not modified. No amiibo keys, dumps or tag data are shipped or downloaded.

### What is New 3DS mode?

**Settings → System → Emulation** has a **New 3DS mode** switch: when it is on, the emulated console reports itself as a New 3DS to the game. The switch applies after the game is reloaded, and the diagnostics export records the state.

## Legal and limits

- **Bring your own games.** No ROMs, keys, BIOS, system files or game assets are provided or linked; there is no piracy support. Only use decrypted ROMs that you legally own and dump yourself.
- **No endorsement.** 3ds2apple is not affiliated with, sponsored or endorsed by Nintendo or Apple, and it is not distributed on the App Store. You sign and install it with your own Apple ID.
- **No guarantees.** Compatibility and performance are per game: some titles may fail to boot or render incorrectly. Compatibility and performance are not guaranteed.
- **macOS is a developer preview.** Its package is not self-contained and its real-device install is not yet verified by the maintainers (issue [#1](https://github.com/HFYKratos/3ds2apple/issues/1)); the Windows and Linux paths are verified.
- **Custom screen layouts are on the GPU path since 0.1.6.** Arbitrary rectangles, rotation and screen swap are drawn by the GPU presenter (0.1.5 and earlier used a slower readback path); a custom layout still applies from the next game load.
- **Cameras are your own input.** The three emulated cameras can show a picture you supply, this device's camera live, or a blank frame; the live camera needs camera permission, frames stay on your device, and this device captures one physical camera at a time.
- **Amiibo is your own data.** The app and its releases ship no amiibo keys, dumps or tag data and download none; load your own decrypted 540-byte dump (amiitool `-d` plaintext or wumiibo identity-only). The app does not decrypt, does not handle keys and refuses an encrypted retail dump; the game's writes stay in session memory, so the dump file is not modified.
- **No CPU JIT by design.** The shipping path is AOT code plus the Zakuro HLE runtime; there is no interpreter fallback.

## Project links

| | |
|---|---|
| **Website** | <https://hfykratos.github.io/3ds2apple/> |
| **Press kit** | <https://hfykratos.github.io/3ds2apple/press/> |
| **Download** | [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases) |
| **Issues** | <https://github.com/HFYKratos/3ds2apple/issues> |
| **Discussions** | <https://github.com/HFYKratos/3ds2apple/discussions> |
| **Contributing** | [CONTRIBUTING.md](CONTRIBUTING.md) |
| **License** | [Apache-2.0](LICENSE) |

## Platform support

| Platform | Support |
|---|---|
| **iPhone / iPad** | iOS 16 and later. One app holds the library, the redesigned in-game menu with native push/pop sub-pages, the full New 3DS control set with in-game layout editing and full gamepad mapping, six landscape and three portrait screen layouts with the eight small-screen positions, the expanded Settings pages (console region / country / language / clock / birthday, New 3DS mode, cameras with pictures and the device camera, amiibo loading from your own decrypted dump, graphics up to 8x internal resolution, texture sampling and a custom-textures enable/disable page), save states, the performance overlay, per-app settings, your own cheat code files and six experimental renderer optimisations. A single-game build runs one title as its own app and can embed the game's decrypted update/DLC data. |
| **Windows** | Windows 10/11 x64. One self-contained launcher executable; builds, signs, installs and pushes without a Mac, exports portable `.32a` builds and unsigned self-contained single-game IPAs (both can carry update/DLC data), and has the advanced AOT build settings in its Settings page. **Verified path.** |
| **macOS** | macOS 13+ (Intel + Apple silicon). SwiftUI launcher using Xcode signing; the package is not self-contained yet and device install is not verified by the maintainers. **Developer preview.** |
| **Linux** | Linux x86_64 desktop (X11 or Wayland). The same GUI launcher as Windows (shared Avalonia UI and engine): imports ROMs and `.32a` packages, **builds GamePacks locally** with the bundled 3dsrecomp + LLVM/LLD 23.1.7 toolchain (or reuses a matching package's build cache), signs and overwrite-installs with the bundled official plumesign-linux, and pushes game data through the bundled devpush build and usbmuxd. Verified end-to-end on the maintainer's CachyOS x86_64 machine, including a Linux-built GamePack exported as `.32a`. **Verified path.** |
| **Build host** | Windows (bundled LLVM/LLD), macOS (Apple clang + Xcode) or Linux (bundled 3dsrecomp + LLVM/LLD 23.1.7). |

## Getting started

**Requirement:** a decrypted 3DS ROM that you own, an iPhone/iPad on iOS 16+ with Developer Mode enabled, a USB cable, and your own Apple ID for signing. No game data is included.

### Windows launcher

1. Download `3ds2apple-<version>-windows-x64.zip` and extract it into a writable folder (not `Program Files`). Install *Apple Devices* so the phone is reachable over USB.
2. Run `3ds2apple-launcher.exe` (not code-signed; check the digest, then *More info → Run anyway*). Run Settings → self-test once and expect it green.
3. **Library → Import** your own decrypted `.3ds`/`.cci` (or a `.32a` build package); for a ROM only the ROM header and SMDH icon/metadata are read.
4. **Deploy**: select the games and press the single deploy button. The launcher compiles one GamePack per game (an imported `.32a` whose build recipe matches reuses its GamePack instead of recompiling), composes a ROM-free IPA, signs and installs it with the bundled Impactor (sign in with your own Apple ID), then pushes only the game data. The launcher checks the phone first: if the installed app and the selected games are already current it skips the deploy entirely; an overwrite update keeps game data, saves and ROMs; if the phone has games that are not in your local library, it lists them and asks before updating (it never deletes them). A free Apple ID signature expires after about 7 days; use **Refresh signing** on the Deploy page to renew it without rebuilding (the app's data and saves are kept). Adding a game or updating its GamePack is still one Deploy that overwrite-installs the new IPA: the app itself is not deleted, and its Documents game data, saves and already-pushed data are preserved; **Refresh signing** only renews the signature of the same IPA.
5. Open the app on the phone and play. A normal multi-game build opens its library; a single-game IPA appears on the home screen under the game's own name and opens straight into that game. Deploy again to add or remove games; pushed game data stays across reinstalls, a clean uninstall clears it.

### macOS launcher

1. Download `3ds2apple-<version>-macos-universal.zip`; you get `3ds2apple-launcher.app` (not notarised; right-click → *Open* on first launch).
2. The package is **not self-contained yet**: it needs macOS 13+, Xcode 15+ with your Apple ID, `xcodegen`, a repository checkout and the built tools (`scripts/build-zakuro-ios.sh`, the `builder` pack CLI and `tools/devpush`). The launcher looks in its bundle, the checkout and `PATH`.
3. Import → Deploy: Apple clang compiles the GamePacks, Xcode automatic signing + `devicectl` installs the composed IPA, and the launcher pushes the game data. Selection rules match Windows. A free Apple ID signature expires after about 7 days; the same **Refresh signing** button on the Deploy page re-signs the last IPA with your local Apple Development certificate (the app's data and saves are kept). Adding a game or updating its GamePack is one Deploy that overwrite-installs a new IPA; the app is not deleted and its game data and saves stay.

### Linux launcher

1. Download `3ds2apple-<version>-linux-x86_64.tar.gz` from [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases/latest) and extract it into a writable folder. The package is self-contained (launcher, pinned ROM-free shell template, bundled plumesign-linux/devpush, the local AOT toolchain — 3dsrecomp + clang/LLD 23.1.7 — and the three licence texts); it needs an x86_64 Linux desktop with X11 or Wayland.
2. Install and start `usbmuxd`, connect the iPhone/iPad by USB, unlock it and tap Trust. The launcher reaches the device through its bundled `devpush` build (the read-only `usbmuxd` socket can be overridden with `THREEDS2APPLE_USBMUXD_SOCKET`).
3. **Import** your own decrypted ROM and build its GamePack locally — the bundled 3dsrecomp + LLVM/LLD 23.1.7 toolchain runs on Linux. Alternatively import a **Finished build package** (`.32a`) built on Windows/macOS; a matching package's GamePack and build cache are reused without recompiling.
4. Open **Settings → Sign in with plumesign** and sign in to your Apple ID in the terminal it opens (password and 2FA stay in that terminal and in plumesign's own store; the launcher never sees or logs them). Select the game and press **Deploy**: the launcher compiles the GamePack, composes a ROM-free IPA, signs and overwrite-installs it with the bundled plumesign, then pushes the game data through `devpush`.
5. A free Apple ID signature expires after about 7 days; the same **Refresh signing** button re-signs and overwrite-installs the last IPA without rebuilding (data and saves are kept). The launcher's `--self-test` checks the payload, tools and licences; on a headless machine run it through `xvfb-run -a`.

### Phone data, saves and limits

- Game data lives in `Documents/Games/<TITLEID>/` (visible in the Files app); saves and save states live in the app container.
- Texture packs live in `Documents/data/<TITLEID>/mods/<TITLEID>/textures`; in a multi-game install a game update lives next to its game data as `Documents/Games/<BASE_TITLEID>/update.cia` and decrypted DLC as `Documents/Games/<BASE_TITLEID>/dlc/*.cia`. A single-game IPA can instead embed update/DLC data inside the signed app, where it is read in place and replaced with the next build — never copied into Documents. All of it is your own local data: nothing is bundled by the project, and a clean uninstall removes the Documents copy.
- The on-screen controls are edited in the in-game menu's **Virtual control options → Edit layout** (drag on the paused picture, then **Done**); the screen layout is under **Settings → Layout → Screen layout**. Presets apply immediately; a custom screen layout applies from the next game load.
- A free Apple ID allows 3 apps per device and about 7 days of signing; on Windows use **Refresh signing** on the Deploy page to renew the last IPA in place (no rebuild, data kept), and on macOS use the same **Refresh signing** button (it re-signs the last IPA with your local Apple Development certificate). Apps from SideStore are refreshed by SideStore. A paid developer account removes those limits.
- Uninstalling the app removes its data; your ROMs on the computer are never touched.

## Download packages and policy

Public builds are published on [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases). Each release carries three platform packages:

- `3ds2apple-<version>-windows-x64.zip` — Windows 10/11 launcher: the self-contained `3ds2apple-launcher.exe` plus `LICENSE`, `NOTICE` and `THIRD_PARTY.md`.
- `3ds2apple-<version>-macos-universal.zip` — macOS 13+ launcher: `3ds2apple-launcher.app` (Intel + Apple silicon) plus `LICENSE`, `NOTICE` and `THIRD_PARTY.md`.
- `3ds2apple-<version>-linux-x86_64.tar.gz` — Linux x86_64 launcher: the self-contained launcher, the pinned ROM-free shell template, the bundled plumesign-linux and devpush builds, the local AOT toolchain (3dsrecomp + clang/LLD 23.1.7) and the three licence texts inside the launcher folder.

From 0.1.1 on the Windows/macOS zips carry those three license texts at their root and the Linux tar carries them inside the launcher folder, byte-identical to the copies in this repository, so a downloaded package is self-contained. They are not published as separate release assets, and the GPL projects listed in [THIRD_PARTY.md](THIRD_PARTY.md) remain read-only references — no GPL code or text is packaged. The 0.1.0 packages predate this and rely on the repository copies. The ROM-free shell template is embedded in all launchers and is not a separate download. GitHub shows the SHA-256 digest of every release asset; no game data is ever attached.

## Build from source

| Component | Build / test |
|---|---|
| Windows launcher | `cd launcher/windows && dotnet build Launcher.slnx -c Release` / `dotnet test Launcher.slnx -c Debug` — see [launcher/windows/README.md](launcher/windows/README.md) |
| macOS launcher | XcodeGen + `xcodebuild` on macOS — see [launcher/macos/README.md](launcher/macos/README.md) |
| Linux launcher | `./launcher/linux/build-linux.sh` (developer build); add `--payload --tar --local-aot` for the release payload (bundles 3dsrecomp + LLVM/LLD 23.1.7) — see [launcher/linux/README.md](launcher/linux/README.md) |
| iOS app / shell | `scripts/build-zakuro-ios.sh` → `scripts/build-ios-app.sh` → `scripts/package-ipa.sh` — see [scripts/README.md](scripts/README.md) |
| Pack CLI (`3ds2apple-pack`) | `cd builder && cargo build --workspace` / `cargo test --workspace` — see [builder/README.md](builder/README.md) |
| Device bridge (`devpush`) | `cargo build --release --manifest-path tools/devpush/Cargo.toml` — see [tools/devpush/README.md](tools/devpush/README.md) |

Host-side self-checks need no ROM, phone or Xcode:

```bash
cd builder && cargo test --workspace
cd launcher/windows && dotnet test Launcher.slnx -c Debug
bash scripts/tests/perf-selfcheck.sh
bash scripts/tests/aot-selfcheck.sh
bash scripts/tests/game-catalog-selfcheck.sh
bash scripts/tests/desktop-aot-selfcheck.sh
```

## Under the hood

### A native port, not an emulator

Each game is recompiled ahead of time: the 3DS code is translated to C by 3dsrecomp and built into an ARM64 `GamePack` on your own computer with a local LLVM or Apple clang toolchain. The phone runs that native code directly through the Zakuro HLE runtime — there is no CPU JIT and no interpreter fallback. The PICA200 GPU path is translated to Metal by MoltenVK, and the GPU presenter draws every screen layout — presets and custom rectangles alike — straight to a `CAMetalLayer` with zero per-frame screen readback.

### One app, your whole library

Every game you select is compiled into its own `GamePack<TITLEID>.dylib` and composed into a single signed app together with a `GameCatalog.json`. Install one app and the whole library travels with it; adding or removing a game means deploying again, and the pushed game data survives reinstalls and updates. Per-game code must live inside the signed IPA because iOS will not load unsigned code from `Documents`.

Each library card is built from what the launcher already read out of the ROM at import time: the game's own SMDH icon, the title in the app's language, the publisher and the pushed game size. The launcher pushes that metadata in `GameInfo.json` next to the game data, so the phone never parses the ROM. A library pushed by an older launcher keeps working: the card falls back to the catalog name, hides the publisher row and draws a placeholder icon until you deploy again.

### Graphical launchers, next to zero setup

There are launchers for Windows, macOS and Linux. On Windows and macOS, import your own decrypted `.3ds`/`.cci`, pick the games and press the one deploy button: the launcher compiles the GamePacks, composes a ROM-free base IPA, signs and installs it with your own Apple ID (bundled official Impactor/plumesign on Windows, Xcode automatic signing on macOS), then pushes only `GameRom.cci` + `GameInfo.json` into the app Documents folder. The Linux launcher shares the same Avalonia UI, engine, portable state and build-package formats: it signs and overwrite-installs with the bundled plumesign-linux (Apple ID/2FA in a terminal) and pushes through the bundled Linux devpush build and usbmuxd, and it also builds GamePacks locally with the bundled 3dsrecomp + LLVM/LLD 23.1.7 toolchain; a matching `.32a` package's GamePack and build cache are reused when one is imported.

The launchers keep a portable data folder beside the executable/.app (or the extracted Linux folder), read the ROM SMDH metadata (icon, localized name, publisher), detect the compile hardware and parallelise 3dsrecomp automatically, and show a startup readiness light plus a self-test so a missing tool never fails a deploy silently. On Windows, Deploy is device-aware: it reads the installed app and pushed games first, skips the work when the phone is already up to date, keeps game data and saves when it overwrites an app, and lists/asks about phone games missing from the local library before updating — their data is never deleted. Each built game can also be exported from the Library through one **Export** dialog as a portable `.32a` package (which can include the user's own game data) or as an unsigned, self-contained single-game IPA for sideloading (the game data is embedded in the IPA, and the game's decrypted update/DLC data can be carried or embedded too); a `.32a` can be imported again through the header's **Import**, and the Settings page's **Advanced build settings** tune the AOT optimisation level, link-time optimisation and fast-math for the next build.

### What the phone shows while you play

The picture is full-bleed: no title bar, card border or game name. While a game runs the system status bar (clock, battery and signal) is hidden, and the app's own game-view overlay is an optional **performance overlay** (off by default; when enabled it sits at the very top edge of the picture, top left, and shows only the frame-rate line until further lines are enabled — frame time, speed, app memory and available memory are opt-in) plus the on-screen controls (the skins' HOME slot is a **Settings** button that opens the in-game menu and can never be hidden, so it is the only in-game menu entry). Configure the overlay under **Settings → Layout → Performance monitoring → Performance overlay**: enable it, add a background, pick one of six places and choose which lines it shows; an install still on the old defaults is migrated once and custom settings are kept; the pause menu's **Virtual controls** card also toggles it. Everything else is kept out of the game view: the AOT state, the renderer path, the Metal HUD state and the per-phase frame timings are recorded in the device log and the diagnostics report (the About page repeats the runtime summary for diagnostics, but nothing is drawn over the game).

The Settings page no longer shows the old "Metal backend" info row and no longer has a first-load graphics warm-up switch: a game is revealed as soon as it loads, and the runtime's pipeline cache still makes later loads of the same title warm. Apple's separate system Metal HUD switch (the GPU/FPS overlay) is off by default since 0.1.6 and lives in Settings → Layout → Performance monitoring.

### Real numbers

On a physical iPhone, **one retail title** run through the Windows launcher path measures **about 57-60 fps** with **AOT 100%** and the **Metal GPU** renderer: `zk_perf` reports GPU 4-6 ms per frame, present 10-11 ms and zero screen readback. These numbers are from the maintainers testing that one title; compatibility and performance are per game and are not guaranteed.

## Repository layout

```text
docs/assets/       app icon, hero and preview art used by this README
.github/           issue report and pull request templates
ios/app/           iOS app: library, in-game menu, touch controls, save states
ios/zakuro-ios/    Zakuro iOS C ABI: GamePack loader, Metal presenter, perf counters
launcher/windows/  Windows launcher (C#/Avalonia), single-file packaging
launcher/macos/    macOS launcher (SwiftUI), Xcode signing and install
builder/           3ds2apple-pack: ROM import, SMDH metadata, packages, GameCatalog
tools/devpush/     device bridge: usbmuxd/house_arrest/AFC push, install verification
tools/winbuild/    Apple-SDK-free LLVM/LLD GamePack cross-build tooling
scripts/           build, package, release and self-check scripts
licenses/          third-party license texts (Impactor MIT, apple-codesign MPL-2.0)
```

## Honest boundaries

- **Compatibility is per game.** Some titles may fail to boot or render incorrectly; reports with the title ID are welcome — see [Issue reports and performance data](#issue-reports-and-performance-data).
- **Custom screen layouts are on the GPU path since 0.1.6.** Arbitrary rectangles, rotation and top/bottom screen swap are drawn by the GPU presenter; 0.1.5 and earlier used the screen-readback path. A custom layout still applies from the next game load.
- **The C-stick depends on the game.** It is reported through the New 3DS nub API; a title that never reads the nub ignores it, and a shell built from an older runtime does not provide it.
- **A mainland-China iPhone can ask for "wireless data" on the first text input.** This is a known iOS quirk: when the system text input first appears (for example the in-game keyboard overlay), UIKit's own dictation/network path check is attributed to the app, so iOS shows its "allow wireless data" alert. The app's only network request is its anonymous GitHub Releases update check (**Settings → General → Check for updates**, on by default; no account, token, analytics or usage data is sent, and nothing about you or your games is uploaded). Choose *Don't Allow* or *Wi-Fi only* and the game and every other feature keep working — the update check follows that permission — and a reinstall can show the alert again. Details in [ios/app/README.md](ios/app/README.md).
- **Older installs and older pushes keep working.** `GameInfo.json` only gains optional fields (schema version stays 1), so game data pushed by a 0.1.0 launcher still validates and plays — until you redeploy, the card has no publisher, no real SMDH icon and no size. An app updated from 0.1.0 keeps its library and saves. A pushed game update from an older launcher still loads: when the launcher recorded the update in `GameInfo.json`, the app checks its size and SHA-256 and refuses a mismatch with an actionable message; without a record it takes the file as before and logs a warning.
- **Packaged update/DLC data stays bound to its build.** A `.32a` or single-game IPA that carries an update only loads that update with the GamePack it was compiled from. A `.32a` using the schema-v2 layout needs the 0.6 launcher on the machine that imports it, while v1 packages and ROM-only single-game IPAs keep working with older versions.
- **Local multiplayer remains research only.** 0.6.0 ships no playable local-wireless or online multiplayer: early host-side and simulator feasibility work is internal research and does not add a user-facing mode, and no release date for multiplayer is promised.
- **The live camera is one at a time.** Pictures can differ per camera, but this device captures a single physical camera at a time: if the inner and an outer camera both use the live camera, the back camera wins and the other camera sees a blank frame.
- **Amiibo needs a decrypted dump.** The app does not decrypt, does not read or look for `keys.bin` and refuses an encrypted retail dump or any other file; put your own decrypted 540-byte `.bin` in `Documents/Amiibo` (amiitool `-d` plaintext or wumiibo identity-only). No amiibo keys, dumps or tag data are shipped or downloaded; the game's writes stay in memory and the dump is not modified.
- **The macOS package is a developer preview.** It is not self-contained and its device install has not been verified by the maintainers yet — the real-device acceptance call is tracked in [#1](https://github.com/HFYKratos/3ds2apple/issues/1); the Windows and Linux packages are the verified paths.
- **Renderer optimisations are experimental.** The six switches under Settings → Graphics ship off, need an app relaunch and only change the GPU path; if a title shows graphical differences, turn them off one by one.
- **Cheat codes are yours to supply.** The app ships no cheat database and downloads none; codes are user text files that should only patch game data — codes that rewrite the game's code can slow an AOT build down — so back up your saves first.
- **Texture packs are user-supplied and colour-PNG only.** HD detail is downscaled to the original texture size, and only textures whose hashes the pack matches are replaced — DDS/KTX and normal maps are ignored.
- **Decrypted content only.** Encrypted CIAs and encrypted game updates are rejected; the launchers never decrypt anything.
- **Large-game compatibility is per game.** Streaming removes the whole-ROM memory limit, but a title still has to be AOT-compatible and validated.
- **No ROMs, keys or BIOS are provided.** Only decrypted ROMs that you own are supported.
- **No CPU JIT by design.** The shipping path is AOT code plus the Zakuro HLE runtime; there is no interpreter fallback.

## Issue reports and performance data

Bug reports and compatibility reports are welcome. Start with the [compatibility report form](.github/ISSUE_TEMPLATE/compatibility-report.yml) (GitHub offers it under **New issue**): it asks for the game title, the 16-hex title ID, region and version (base/update/DLC), device model and iOS version, the 3ds2apple version or commit, the AOT state, what happens and how to reproduce it. Never attach ROMs, decryption keys, BIOS/firmware, generated C, screenshots or recordings that contain game art, signed IPAs, Apple credentials or a device UDID.

Every build can export a diagnostics report from **Settings → Debug → Diagnostics**: **Export logs** writes the report and the session log and opens the system share sheet, **Copy diagnostics path** puts the report's `Documents/Diagnostics/…` path on the clipboard (writing a report first when there is none), and **Copy diagnostics summary** copies a short `key=value` block for pasting straight into an issue. The in-game menu's **Export logs** still works and is the right one when frame and stutter counters matter (opening the menu pauses the frame loop); the Settings route still contains the complete session log. Each export is kept at `Documents/Diagnostics/<timestamp>.txt` in the app container (the last five are kept); the folder appears in the Files app under **On My iPhone → 3ds2apple → Diagnostics**, or you can pull it over USB with the device bridge:

```bash
devpush ls  --bundle-id com.kratos.3ds2apple --remote Documents/Diagnostics
devpush get --bundle-id com.kratos.3ds2apple --remote Documents/Diagnostics/<timestamp>.txt --local diagnostics.txt
```

The report carries the app version and bundle, device model code (for example `iPhone10,3`) and iOS build, GPU name, the AOT proof (`aot_percent`, `aot_fallbacks`), the renderer path, the frame-cap/fast-forward/render-scale settings, per-phase frame timings, installed skins, settings and both app logs — and no Apple ID, UDID, serial number, vendor identifier or personalised device name. From 0.1.1 on it also counts stutter (`>33.3 ms` frames) and severe stutter (`>100 ms`), with the per-minute rate, the worst frame, per-phase attribution and the 20 most recent spikes. For a stutter report ("mostly 57-60 fps but it hitches now and then") also say when and where it happens (title + scene/menu), whether a second run is better, and which launcher path and settings you used. **Attach the diagnostics file**: the counters and spikes are the measurement, so a stutter report without it usually just gets a request for it.

Testers with a Mac and an iPhone/iPad are especially useful: the [macOS acceptance form](.github/ISSUE_TEMPLATE/macos-acceptance.yml) walks through the checklist in [launcher/macos/README.md](launcher/macos/README.md#real-device-acceptance) (Xcode signing, `devicectl` install, `devpush` push) and records the result.

## Contributing and release

- [CONTRIBUTING.md](CONTRIBUTING.md) — contribution rules, issue reports and the release policy.
- [Issue templates](.github/ISSUE_TEMPLATE) — compatibility reports and the macOS real-device acceptance checklist.
- [LICENSE](LICENSE) — Apache-2.0.
- [THIRD_PARTY.md](THIRD_PARTY.md) and [NOTICE](NOTICE) — third-party components and legal notices.

## Thanks

3ds2apple stands on open-source work: **Zakuro** (MIT) for the HLE runtime and PICA200 renderer, **3dsrecomp** (MIT) for the static recompiler, **MoltenVK** (Apache-2.0) for Vulkan on Metal, **Impactor** (MIT) and **apple-codesign** (MPL-2.0) for signing from Windows, **pocket-native** (MIT) for the iOS native-port reference, and the LLVM project for the compile toolchain. Thanks also to everyone testing builds on real hardware.

## License and legal

3ds2apple is licensed under **Apache-2.0** (see [LICENSE](LICENSE)). It ships no Nintendo ROMs, decryption keys, BIOS, system files, game assets or gameplay screenshots, and provides no ROM download or piracy support. Only use games that you legally own and dump yourself. 3ds2apple is not affiliated with, sponsored or endorsed by Nintendo or Apple.

Third-party components and licenses are listed in [THIRD_PARTY.md](THIRD_PARTY.md) and [NOTICE](NOTICE). The Windows launcher bundles the official Impactor v2.7.3 + plumesign release files unmodified (MIT; the embedded apple-codesign 0.29.0 is MPL-2.0) and keeps the license texts in [licenses/impactor](licenses/impactor); the macOS launcher signs through Xcode instead and does not bundle Impactor. The iOS shell template and the macOS launcher embed the unmodified MoltenVK 1.4.2 framework (Apache-2.0). GPL projects are read as architecture references only — no GPL code or text is copied into this repository or packaged with it.
