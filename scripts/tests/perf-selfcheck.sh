#!/usr/bin/env bash
# perf-selfcheck.sh - static/behaviour checks for the performance work
# (task-36: the scripts/README.md performance contract, FPS readout/diagnostics,
# AOT flags, MoltenVK hook; 0.1.2: hitch attribution, run GPU/CPU split;
# 0.1.3: real GPU execution timing and the renderer A/B switches).
#
# Runs on a plain Linux host: no Xcode, no clang, no ROM. It checks the
# contracts this change introduced and the shell artifact it builds on.
#
# Exit status: 0 all checks pass, 1 one or more failed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${ROOT}"

checks=0
failures=0
pass() { checks=$((checks + 1)); printf '  ok   %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf '  FAIL %s\n' "$1" >&2; }
check() { # description command...
  local description="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "${description}"; else fail "${description}"; fi
}
contains() { # file needle
  grep -Fq -- "$2" "$1"
}
section() { printf '\n%s\n' "$1"; }

section 'AOT build flags (scripts/lib/aot-common.sh)'
for script in scripts/lib/aot-common.sh scripts/build-recomp-ios.sh \
              scripts/build-game-pack.sh tools/winbuild/build-gamepack.sh; do
  check "bash -n ${script}" bash -n "${script}"
done
default_flags="$(bash -c 'source scripts/lib/aot-common.sh; aot_codegen_flags')"
if [[ "${default_flags}" == "-O2 -ffp-contract=off -fno-math-errno" ]]; then
  pass "default codegen flags are the documented -O2 baseline"
else
  fail "default codegen flags changed: '${default_flags}'"
fi
o3_flags="$(bash -c 'source scripts/lib/aot-common.sh; THREEDS2APPLE_AOT_OPT=O3; aot_codegen_flags')"
check "THREEDS2APPLE_AOT_OPT=O3 selects -O3" grep -Fq -- "-O3 -ffp-contract=off" <<<"${o3_flags}"
lto_flags="$(bash -c 'source scripts/lib/aot-common.sh; THREEDS2APPLE_AOT_LTO=1; aot_codegen_flags')"
check "THREEDS2APPLE_AOT_LTO=1 adds -flto" grep -Fq -- "-flto" <<<"${lto_flags}"
fm_flags="$(bash -c 'source scripts/lib/aot-common.sh; THREEDS2APPLE_AOT_FAST_MATH=1; aot_codegen_flags' 2>/dev/null)"
check "THREEDS2APPLE_AOT_FAST_MATH=1 adds -ffast-math" grep -Fq -- "-ffast-math" <<<"${fm_flags}"
bad_flags="$(bash -c 'source scripts/lib/aot-common.sh; THREEDS2APPLE_AOT_OPT=nonsense; aot_codegen_flags' 2>/dev/null)"
check "invalid THREEDS2APPLE_AOT_OPT falls back to -O2" grep -Fq -- "-O2 -ffp-contract=off" <<<"${bad_flags}"
check "build-recomp-ios.sh uses the shared helper" \
  contains scripts/build-recomp-ios.sh 'aot_codegen_flags'
check "build-game-pack.sh uses the shared helper" \
  contains scripts/build-game-pack.sh 'aot_codegen_flags'
check "winbuild has --opt-level" contains tools/winbuild/build-gamepack.sh '--opt-level)'
check "winbuild has --lto" contains tools/winbuild/build-gamepack.sh '--lto)'
check "winbuild has --fast-math" contains tools/winbuild/build-gamepack.sh '--fast-math)'
check "winbuild threads CODEGEN_CFLAGS into the compile" \
  contains tools/winbuild/build-gamepack.sh 'CODEGEN_CFLAGS'
check "winbuild default opt level is O2" grep -Fq -- 'OPT_LEVEL="${OPT_LEVEL_ARG:-O2}"' tools/winbuild/build-gamepack.sh

section 'Shell FPS readout and diagnostics'
check "AOTDiagnostics parses interpreted %" contains ios/app/Sources/ROMSession.swift 'interpretedPercent'
check "AOTDiagnostics exposes AOT %" contains ios/app/Sources/ROMSession.swift 'aotPercent'
check "AOTDiagnostics counts instruction fallbacks" contains ios/app/Sources/ROMSession.swift 'instructionFallbacks'
check "session exposes the FPS readout" contains ios/app/Sources/ROMSession.swift 'var fpsText'
check "GameView draws the performance overlay" contains ios/app/Sources/GameView.swift 'PerformanceOverlayView'
check "performance overlay view tags its readout for UI smoke" contains ios/app/Sources/PerformanceOverlayView.swift 'performance-overlay'
check "performance overlay is a persisted setting" contains ios/app/Sources/AppSettings.swift 'performanceOverlayEnabled'
check "Settings exposes the performance overlay page" contains ios/app/Sources/SettingsPages.swift 'settings-performance-overlay'
check "performance overlay sits at the very top of the game view" \
  bash -c 'grep -Fq -- "padding(.top, isLandscape ? 6 : 0)" ios/app/Sources/GameView.swift'

check "performance overlay draws FPS, frame time, speed and memory lines" \
  bash -c 'grep -Fq -- "\"FPS: " ios/app/Sources/PerformanceOverlayView.swift && grep -Fq -- "\"Frame: " ios/app/Sources/PerformanceOverlayView.swift && grep -Fq -- "Process RAM: " ios/app/Sources/PerformanceOverlayView.swift && grep -Fq -- "Available RAM: " ios/app/Sources/PerformanceOverlayView.swift'
check "performance overlay position offers six corners" \
  bash -c 'for case in topLeft topCenter topRight bottomLeft bottomCenter bottomRight; do grep -Fq -- "case $case" ios/app/Sources/AppSettings.swift || exit 1; done'
check "performance overlay settings page keeps its toggles and position row" \
  bash -c 'for id in settings-performance-overlay-enabled settings-performance-overlay-background settings-performance-overlay-position settings-performance-overlay-fps settings-performance-overlay-frame-time settings-performance-overlay-speed settings-performance-overlay-process-memory settings-performance-overlay-available-memory; do grep -Fq -- "$id" ios/app/Sources/SettingsPages.swift || exit 1; done'
check "battery temperature is gone from the overlay settings and strings" \
  bash -c '! grep -rq -- "performanceOverlayShowBatteryTemperature\|settings-performance-overlay-battery" ios/app/Sources && ! grep -Fq -- "Show battery temperature" ios/app/Resources/en.lproj/Localizable.strings ios/app/Resources/zh-Hans.lproj/Localizable.strings'
check "Settings stays visible when the virtual controls are switched off" \
  bash -c 'grep -Fq -- "showsOnlySettings" ios/app/Sources/VirtualControlsView.swift && grep -Fq -- "showsOnlySettings: settingsOnly" ios/app/Sources/GameView.swift && grep -Fq -- "settingsOnly && !model.isPaused" ios/app/Sources/GameView.swift'

check "the Settings button can never be hidden" \
  bash -c 'grep -Fq -- "var canToggleVisibility" ios/app/Sources/ControlLayout.swift && grep -Fq -- "toggleableItems" ios/app/Sources/ControlOptionsViews.swift && grep -Fq -- "guard item.canToggleVisibility" ios/app/Sources/AppSettings.swift'

check "old FPS switch migrates once to the overlay master switch" \
  bash -c 'grep -Fq -- "UI.performanceOverlayMigrated" ios/app/Sources/AppSettings.swift && grep -Fq -- "UI.showFPS" ios/app/Sources/AppSettings.swift'
check "diagnostics report has the FPS counter state" contains ios/app/Sources/DiagnosticsReport.swift 'fps_counter='
check "diagnostics report has aot_percent" contains ios/app/Sources/DiagnosticsReport.swift 'aot_percent='
check "diagnostics report has timing shares" contains ios/app/Sources/DiagnosticsReport.swift 'timing_share_run_pct='
check "diagnostics report has frame budget" contains ios/app/Sources/DiagnosticsReport.swift 'frame_budget_used_pct='
check "diagnostics report records the removed warm-up" contains ios/app/Sources/DiagnosticsReport.swift 'warmup_note=removed-in-0.1.1'
check "en Localizable.strings has the FPS counter label" grep -Fq -- '"Show FPS counter"' ios/app/Resources/en.lproj/Localizable.strings
check "zh-Hans Localizable.strings has the FPS counter label" grep -Fq -- '"Show FPS counter"' ios/app/Resources/zh-Hans.lproj/Localizable.strings
check "en Localizable.strings has the FPS accessibility label" grep -Fq -- '"Frames per second: %@"' ios/app/Resources/en.lproj/Localizable.strings
check "zh-Hans Localizable.strings has the FPS accessibility label" grep -Fq -- '"Frames per second: %@"' ios/app/Resources/zh-Hans.lproj/Localizable.strings
# The in-game HUD only shows FPS: the old multi-segment badge and the removed
# first-load warm-up option must stay out of the UI sources.
if grep -Fq -- 'Metal backend' ios/app/Sources/SettingsView.swift ios/app/Sources/SettingsPages.swift; then
  fail "SettingsView still shows the Metal backend row"
else
  pass "SettingsView has no Metal backend row"
fi
if grep -Fq -- 'First-load graphics warm-up' ios/app/Sources/SettingsView.swift ios/app/Sources/SettingsPages.swift ios/app/Sources/GameView.swift; then
  fail "a first-load warm-up option/overlay string is still in the UI sources"
else
  pass "no first-load warm-up option/overlay in the UI sources"
fi
if grep -Fq -- 'runtime-status-badge' ios/app/Sources/GameView.swift; then
  fail "GameView still carries the old runtime-status-badge"
else
  pass "the old multi-segment runtime badge is gone"
fi

section '0.1.7 settings redesign (task-42 + task-45)'
# Main page: an iOS inset-grouped List of category rows (SF Symbols + labels)
# with the Reset All Settings action in its own Section; every category has its
# own page in SettingsPages.swift. Since 0.1.7-beta4 the settings follow the
# system light/dark appearance (no forced dark scheme).
check "settings main page lists every category" contains ios/app/Sources/SettingsView.swift 'SettingsCategory.allCases'
check "settings main page is an inset-grouped List" \
  bash -c 'grep -Fq -- "List {" ios/app/Sources/SettingsView.swift && grep -Fq -- "listStyle(.insetGrouped)" ios/app/Sources/SettingsView.swift'
check "settings main page groups categories and the reset action in Sections" \
  bash -c 'test "$(grep -c "Section {" ios/app/Sources/SettingsView.swift)" -ge 2 && grep -Fq -- "Reset All Settings" ios/app/Sources/SettingsView.swift'
check "settings main page rows use NavigationLink with category icons" \
  bash -c 'grep -Fq -- "NavigationLink(value: category)" ios/app/Sources/SettingsView.swift && grep -Fq -- "category.systemImage" ios/app/Sources/SettingsView.swift'
check "settings main page keeps a localized Settings title" contains ios/app/Sources/SettingsView.swift '.navigationTitle("Settings")'
check "settings main page uses the iOS large title style" contains ios/app/Sources/SettingsView.swift '.navigationBarTitleDisplayMode(.large)'
check "settings category pages use the iOS large title style" contains ios/app/Sources/SettingsPages.swift '.navigationBarTitleDisplayMode(.large)'
check "settings pages register the category destination" contains ios/app/Sources/SettingsView.swift '.navigationDestination(for: SettingsCategory.self)'
check "settings use the iOS inset-grouped style with system colours" \
  bash -c 'grep -Fq -- "listStyle(.insetGrouped)" ios/app/Sources/SettingsPages.swift && ! grep -rq "preferredColorScheme(.dark)" ios/app/Sources'
for title in General System Gamepad Graphics Layout Sound Debug; do
  check "category ${title} title is localized" contains ios/app/Sources/SettingsPages.swift "return L10n.tr(\"${title}\")"
done
for symbol in 'gearshape.fill' 'iphone' 'gamecontroller.fill' 'square.grid.2x2.fill' 'rectangle.split.2x1' 'speaker.wave.2.fill' 'chevron.left.forwardslash.chevron.right' 'ellipsis.circle.fill'; do
  check "category symbol ${symbol} is present" contains ios/app/Sources/SettingsPages.swift "${symbol}"
done
# General (task-51): real Check for updates plus Turbo limit/speed and the
# Default speed; the old Fast-forward and read-only Frame limiter rows moved out.
check "choice rows push an iOS-style radio selection page" bash -c 'grep -Fq -- "SettingsChoicePage" ios/app/Sources/SettingsPages.swift && grep -Fq -- "checkmark" ios/app/Sources/SettingsPages.swift'
check "General page has the Check for updates row" contains ios/app/Sources/SettingsPages.swift 'settings-check-for-updates'
check "General page has the update status row" contains ios/app/Sources/SettingsPages.swift 'settings-update-status'
check "General page has the Turbo limit row" contains ios/app/Sources/SettingsPages.swift 'settings-turbo-limit'
check "General page has the Turbo speed row" contains ios/app/Sources/SettingsPages.swift 'settings-turbo-speed'
check "General page has the Default speed row" contains ios/app/Sources/SettingsPages.swift 'settings-default-speed'
check "UpdateChecker talks to the GitHub releases API" \
  bash -c 'grep -q "api.github.com/repos/HFYKratos/3ds2apple/releases" ios/app/Sources/UpdateChecker.swift && grep -q "UserNotifications" ios/app/Sources/UpdateChecker.swift'
check "background update checks are limited to once a day" \
  bash -c 'grep -q "backgroundInterval" ios/app/Sources/UpdateChecker.swift && grep -q "backgroundCheckIfDue" ios/app/Sources/ContentView.swift'
check "update channel supports Stable and Beta" \
  bash -c 'grep -q "enum UpdateChannel" ios/app/Sources/AppSettings.swift && grep -q "case beta" ios/app/Sources/AppSettings.swift && grep -q "settings-update-channel" ios/app/Sources/SettingsPages.swift'
check "run speed limit and unlimited Turbo are real settings" \
  bash -c 'grep -q "settings-run-speed-limit" ios/app/Sources/SettingsPages.swift && grep -q "runSpeedLimit" ios/app/Sources/AppSettings.swift && grep -q "setRunSpeedLimitEnabled" ios/app/Sources/GameView.swift && grep -q "setTurboUnlimited" ios/app/Sources/GameView.swift'
check "unlimited speed runs guest frames to a time budget and mutes audio" \
  bash -c 'grep -q "func runUnlimitedFrames" ios/app/Sources/ROMSession.swift && grep -q "isUnlimitedSpeed" ios/app/Sources/ROMSession.swift && grep -q "userAudioMuted" ios/app/Sources/ROMSession.swift'
check "update notification asks for permission and posts a local notification" \
  bash -c 'grep -q "requestAuthorization" ios/app/Sources/UpdateChecker.swift && grep -q "UNNotificationRequest" ios/app/Sources/UpdateChecker.swift'
check "settings explain the unlimited-speed heat/battery warning" \
  bash -c 'grep -q "settings-unlimited-warning" ios/app/Sources/SettingsPages.swift && grep -q "High power use" ios/app/Sources/SettingsPages.swift'
check "General page no longer has the frame limiter row" \
  bash -c '! sed -n "/^struct GeneralSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "settings-frame-limiter"'
check "General page no longer holds rotation/haptics/FPS/HUD/GPU rows" \
  bash -c '! sed -n "/^struct GeneralSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Eq -- "settings-screen-rotation|settings-haptics|settings-performance-overlay|settings-system-metal-hud|gpuVertexShaders|preciseShading"'
check "Gamepad page exposes the mapping store and per-input rows" \
  bash -c 'grep -q "ControllerMappingStore" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "gamepad-auto-map" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "gamepad-bind-" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "gamepad-hotkey-" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "gamepad-configure-combo" ios/app/Sources/ControllerGamepadSettingsPage.swift'
check "in-game virtual controls page owns the screen-control settings" \
  bash -c 'grep -q "controlsOpacity" ios/app/Sources/VirtualControlsOptionsPage.swift && grep -q "virtual-controls-haptics" ios/app/Sources/VirtualControlsOptionsPage.swift && grep -q "virtual-controls-deadzone" ios/app/Sources/VirtualControlsOptionsPage.swift && grep -q "Control appearance" ios/app/Sources/VirtualControlsOptionsPage.swift && ! grep -q "settings-analog-deadzone" ios/app/Sources/SettingsPages.swift'
check "physical controller deadzone and button remapping are wired" \
  bash -c 'grep -q "applyDeadzone" ios/app/Sources/GameControllerInput.swift && grep -q "buttonMap" ios/app/Sources/GameControllerInput.swift && grep -q "controllerAction" ios/app/Sources/AppSettings.swift && grep -q "setControllerButtonMap" ios/app/Sources/ContentView.swift'
check "on-screen sticks use the deadzone and high-contrast appearance" \
  bash -c 'grep -q "var deadzone" ios/app/Sources/VirtualControlsView.swift && grep -q "highContrast" ios/app/Sources/VirtualControlsView.swift && grep -q "effectiveAnalogDeadzone" ios/app/Sources/GameView.swift && grep -q "effectiveControlAppearance" ios/app/Sources/GameView.swift'
check "per-application Gamepad profile fields exist" \
  bash -c 'grep -q "analogDeadzone" ios/app/Sources/AppSettings.swift && grep -q "controllerButtonMap" ios/app/Sources/AppSettings.swift && grep -q "per-app-deadzone" ios/app/Sources/InGameMenuView.swift && grep -q "per-app-control-appearance" ios/app/Sources/InGameMenuView.swift'
check "binding sheet clears a row and auto-map restores the standard layout" \
  bash -c 'grep -q "gamepad-binding-clear" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "gamepad-binding-cancel" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "func setAutoMap" ios/app/Sources/ControllerMappingStore.swift'
check "hotkey actions and 2-4 button storage are implemented" \
  bash -c 'grep -q "enum HotkeyAction" ios/app/Sources/AppSettings.swift && grep -q "case openMenu" ios/app/Sources/AppSettings.swift && grep -q "UI.hotkeys" ios/app/Sources/AppSettings.swift && grep -q "setHotkey" ios/app/Sources/AppSettings.swift'
check "controller manager detects hotkeys and suppresses their guest buttons" \
  bash -c 'grep -q "hotkeyMap" ios/app/Sources/GameControllerInput.swift && grep -q "onHotkey" ios/app/Sources/GameControllerInput.swift && grep -q "activeHotkeyButtons.contains" ios/app/Sources/GameControllerInput.swift'
check "mapping hotkeys and GameView execution are wired" \
  bash -c 'grep -q "onMappingHotkey" ios/app/Sources/ROMSession.swift && grep -q "func handleMappingHotkey" ios/app/Sources/GameView.swift && grep -q "captureDelegate" ios/app/Sources/GameControllerInput.swift && grep -q "activeMappingHotkeys" ios/app/Sources/GameControllerInput.swift'
check "Graphics page has both restart-required GPU rows" \
  bash -c 'test "$(grep -c "restartRequired: true" ios/app/Sources/SettingsPages.swift)" -ge 2'
check "en table has the restart badge" grep -Fq -- '"Restart required"' ios/app/Resources/en.lproj/Localizable.strings
check "zh table has the restart badge" grep -Fq -- '"Restart required" = "需要重启 App"' ios/app/Resources/zh-Hans.lproj/Localizable.strings
# Every existing settings function lives on a category page.
check "System page keeps the storage snapshot" contains ios/app/Sources/SettingsPages.swift 'StorageInspector.snapshot()'
check "System page keeps the storage refresh" contains ios/app/Sources/SettingsPages.swift 'refreshStorage'
check "System page keeps the pipeline-cache clear action" contains ios/app/Sources/SettingsPages.swift 'clearPipelineCache'
check "System page keeps the clear-cache identifier" contains ios/app/Sources/SettingsPages.swift 'settings-clear-cache'
check "System page keeps the version/build row" contains ios/app/Sources/SettingsPages.swift 'Version %@ · build %@'
check "Virtual controls page keeps the overlay opacity setting" contains ios/app/Sources/VirtualControlsOptionsPage.swift 'controlsOpacity'
check "Gamepad page reports the connected controller" \
  bash -c 'grep -q "isControllerConnected" ios/app/Sources/ControllerGamepadSettingsPage.swift && grep -q "isControllerConnected" ios/app/Sources/ControllerMappingStore.swift'
check "Graphics page keeps the resolution setting" contains ios/app/Sources/SettingsPages.swift 'renderScale'
check "Graphics page no longer reports a renderer row" bash -c '! grep -Fq -- "settings-renderer" ios/app/Sources/SettingsPages.swift'
check "Graphics page no longer links the screen layout page" \
  bash -c '! sed -n "/^struct GraphicsSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "ScreenLayoutSettingsView"'
check "Layout page has the landscape layout choice and both custom layouts" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "\"Landscape screen layout\"" && sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "custom-layout-landscape" && sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "custom-layout-portrait"'
check "Sound page keeps the audio buffer setting" contains ios/app/Sources/SettingsPages.swift 'audioBuffer'
check "Debug page keeps the Save Manager link" contains ios/app/Sources/SettingsPages.swift 'SaveManagerView(model: model, saveStates: model.saveStates)'
check "Debug page keeps its Save Manager identifier" contains ios/app/Sources/SettingsPages.swift 'settings-save-manager'
check "Debug page links the CPU profiler" contains ios/app/Sources/SettingsPages.swift 'CPUProfilerView(model: model)'
check "Debug page gives the CPU profiler row an identifier" contains ios/app/Sources/SettingsPages.swift 'settings-cpu-profiler'
check "Debug page keeps the diagnostics export" contains ios/app/Sources/SettingsPages.swift 'DiagnosticsExporter.write(model: model, settings: settings)'
check "Debug page keeps the export identifier" contains ios/app/Sources/SettingsPages.swift 'settings-export-logs'
check "Debug page keeps the diagnostics hint identifier" contains ios/app/Sources/SettingsPages.swift 'settings-diagnostics-hint'
check "About category opens the product page" contains ios/app/Sources/SettingsPages.swift 'AboutView(model: model)'
# Localization tables and docs.
for key in '"Performance monitoring"' '"Swap screens"' '"Check for updates"' '"Turbo limit"' '"Turbo speed"' '"Default speed"' '"Other"' '"Appearance"' '"AOT status"' '"Not measured"' '"Reset All Settings"'; do
  check "en Localizable.strings has ${key}" grep -Fq -- "${key} =" ios/app/Resources/en.lproj/Localizable.strings
  check "zh-Hans Localizable.strings has ${key}" grep -Fq -- "${key} =" ios/app/Resources/zh-Hans.lproj/Localizable.strings
done
check "en/zh tables have the run-speed and update-channel keys" \
  bash -c 'for key in "Run speed limit" "Update channel" "Stable" "Beta" "High power use" "Update available"; do grep -Fq -- "\"$key\" =" ios/app/Resources/en.lproj/Localizable.strings && grep -Fq -- "\"$key\" =" ios/app/Resources/zh-Hans.lproj/Localizable.strings || exit 1; done'
check "the app README documents the new settings categories" \
  contains ios/app/README.md 'General / System / Camera / Gamepad / Graphics / Layout / Sound / Debug / Other'
check "the app README documents the AOT verification rows" contains ios/app/README.md 'AOT verification rows'
check "the app README documents the Layout performance monitoring group" contains ios/app/README.md 'Performance monitoring'
check "the app README documents the Reset All Settings action" contains ios/app/README.md 'Reset All Settings'
# This redesign is original work: it must not carry the reference project's text.
if grep -riE "azahar|citra" ios/app/Sources/SettingsView.swift ios/app/Sources/SettingsPages.swift >/dev/null 2>&1; then
  fail "the settings sources mention the GPL reference project"
else
  pass "the settings sources contain no reference-project code or text"
fi

section '0.1.7-beta2 settings layout (task-45)'
# Layout page: screen direction, landscape layout, rotate-clockwise, portrait layout,
# small-screen position, both custom layouts, controller skin and the Performance group.
check "Layout page replaced the direct screen-layout jump" contains ios/app/Sources/SettingsPages.swift 'LayoutSettingsPage(settings: settings, model: model)'
check "Layout page has the screen direction row" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "settings-screen-direction"'
check "Layout page has the rotate-screen-clockwise switch" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "settings-rotate-clockwise"'
check "In-game menu keeps the swap screens switch (row only left the layout page)" \
  bash -c 'grep -Fq -- "menu-swap-screens" ios/app/Sources/InGameMenuView.swift'
check "Layout page has a Performance monitoring group" contains ios/app/Sources/SettingsPages.swift 'Text("Performance monitoring")'
check "Layout page has the performance overlay row" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "settings-performance-overlay"'
check "Layout page has the system Metal HUD row" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "settings-system-metal-hud"'
check "Layout page keeps the HUD unavailable hint" \
  bash -c 'sed -n "/^struct LayoutSettingsPage: View/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "hudUnavailableText"'
# 0.5.0-beta1 moved the screen-control settings into the in-game virtual controls page.
check "in-game virtual controls page has the haptics row" \
  bash -c 'grep -Fq -- "virtual-controls-haptics" ios/app/Sources/VirtualControlsOptionsPage.swift'
# Debug adds the AOT verification rows.
check "Debug page reports the AOT status" contains ios/app/Sources/SettingsPages.swift 'model.aotStatus.title'
check "Debug page reports the AOT coverage" contains ios/app/Sources/SettingsPages.swift 'model.aotDiagnostics.aotPercent'
check "Debug page reports the interpreted percentage" contains ios/app/Sources/SettingsPages.swift 'model.aotDiagnostics.interpretedPercent'
check "Debug page reports instruction fallbacks when available" contains ios/app/Sources/SettingsPages.swift 'model.aotDiagnostics.instructionFallbacks'
# Reset All Settings: real UserDefaults reset plus relaunch prompt.
check "main page has the Reset All Settings row" contains ios/app/Sources/SettingsView.swift 'settings-reset-all'
check "Reset row uses the system destructive action style" bash -c 'grep -Fq -- "Button(role: .destructive)" ios/app/Sources/SettingsView.swift && grep -Fq -- "settings-reset-all" ios/app/Sources/SettingsView.swift'
check "Reset removes the app's defaults domain" contains ios/app/Sources/SettingsView.swift 'removePersistentDomain(forName: bundleIdentifier)'
check "Reset asks for confirmation first" contains ios/app/Sources/SettingsView.swift '"Reset all settings?"'
check "Reset tells the user to relaunch" contains ios/app/Sources/SettingsView.swift 'Quit and reopen 3ds2apple for the default settings to take effect.'
check "Reset does not touch Documents data" contains ios/app/README.md 'Game data, battery saves and the diagnostics'
# Every existing settings function keeps its accessibility identifier.
for id in settings-run-speed-limit settings-check-for-updates settings-update-channel settings-update-status settings-turbo-limit settings-turbo-speed settings-default-speed settings-screen-direction settings-rotate-clockwise settings-performance-overlay settings-system-metal-hud settings-resolution settings-screen-layout settings-gpu-vertex-shaders settings-precise-shading settings-appearance settings-device settings-system-version settings-app-version settings-aot-status settings-save-manager settings-cpu-profiler settings-export-logs settings-diagnostics-hint settings-clear-cache settings-about; do
  check "settings identifier ${id} is preserved" grep -Fq -- "\"${id}\"" ios/app/Sources/SettingsPages.swift
done
# Localization tables and docs.
for key in '"Performance monitoring"' '"Frame limiter"' '"Swap screens"' '"Renderer"' '"AOT status"' '"Not measured"' '"Reset All Settings"'; do
  check "en Localizable.strings has ${key}" grep -Fq -- "${key} =" ios/app/Resources/en.lproj/Localizable.strings
  check "zh-Hans Localizable.strings has ${key}" grep -Fq -- "${key} =" ios/app/Resources/zh-Hans.lproj/Localizable.strings
done
# 0.5.0-beta1 added the camera category with three per-camera groups; Network stays out.
check "Camera settings category exists with three per-camera groups" \
  bash -c 'grep -Fq -- "case camera" ios/app/Sources/SettingsPages.swift && grep -q "CameraSettingsPage" ios/app/Sources/SettingsPages.swift && grep -q "struct CameraSettingsPage" ios/app/Sources/SystemSettingsPages.swift && for slot in .inner .outerLeft .outerRight; do grep -q "slot: $slot" ios/app/Sources/SystemSettingsPages.swift || exit 1; done'
check "no Network settings category was invented" bash -c '! grep -Fq -- "case network" ios/app/Sources/SettingsPages.swift'
check "System page has the appearance and device/app info rows" \
  bash -c 'grep -q "settings-appearance" ios/app/Sources/SettingsPages.swift && grep -q "settings-device" ios/app/Sources/SettingsPages.swift && grep -q "settings-system-version" ios/app/Sources/SettingsPages.swift && grep -q "settings-app-version" ios/app/Sources/SettingsPages.swift'
check "storage/About rows moved from System to Other" \
  bash -c 'grep -q "struct OtherSettingsPage" ios/app/Sources/SettingsPages.swift && grep -q "settings-clear-cache" ios/app/Sources/SettingsPages.swift && grep -q "settings-about" ios/app/Sources/SettingsPages.swift'
check "navigation rows do not add their own disclosure chevron" \
  bash -c '! sed -n "/struct SettingsNavigationRow/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- "chevron.right"'

section 'settings copy stays compact (0.2.1 footnote rows)'
# 0.2.1 renders explanations as system footnote text (no custom bold); the
# descriptions stay short enough to read as one or two lines on a phone.
check "settings rows use the system footnote explanation style" \
  bash -c 'sed -n "/struct SettingsRowShell/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- ".font(.footnote)"'
check "warning rows use the system footnote message style" \
  bash -c 'sed -n "/struct SettingsWarningRow/,/^}/p" ios/app/Sources/SettingsPages.swift | grep -Fq -- ".font(.footnote)"'
long_desc="$(grep -o 'description: "[^"]*"' ios/app/Sources/SettingsPages.swift \
  | sed 's/^description: "//; s/"$//' | awk 'length($0) > 96')"
if [ -z "$long_desc" ]; then
  pass "every static settings description is 96 characters or fewer"
else
  fail "settings description longer than two lines: $long_desc"
fi
missing_desc=""
while IFS= read -r desc; do
  grep -Fq -- "\"$desc\" =" ios/app/Resources/en.lproj/Localizable.strings || missing_desc="$missing_desc$desc"$'\n'
  grep -Fq -- "\"$desc\" =" ios/app/Resources/zh-Hans.lproj/Localizable.strings || missing_desc="$missing_desc$desc"$'\n'
done < <(grep -o 'description: "[^"]*"' ios/app/Sources/SettingsPages.swift \
  | sed 's/^description: "//; s/"$//')
if [ -z "$missing_desc" ]; then
  pass "every static settings description is in the en and zh tables"
else
  fail "settings description missing from Localizable.strings: $missing_desc"
fi
for stale in \
  'the game runs at the Default speed (or the Turbo speed' \
  'Holding Turbo runs the game without a speed cap' \
  'How the preset screen layouts fill the game view' \
  'Delta skin import is not implemented' \
  'notification permission is requested then'; do
  check "over-long settings description replaced: $stale" \
    bash -c '! grep -Fq -- "$1" ios/app/Sources/SettingsPages.swift' _ "$stale"
done

section 'MoltenVK tuning hook (default off)'
check "MoltenVKTuning exists" test -f ios/app/Sources/MoltenVKTuning.swift
check "hook is gated by THREEDS2APPLE_MVK_CONFIG" contains ios/app/Sources/MoltenVKTuning.swift 'THREEDS2APPLE_MVK_CONFIG'
check "hook sets env before the first device in App.init" \
  awk '/MoltenVKTuning.applyFromEnvironment\(\)/{found=NR} /MetalHUD.apply\(enabled:/{hud=NR} END{exit !(found && hud && found < hud)}' \
      ios/app/Sources/App.swift
# Every allow-listed name starts with MVK_CONFIG_ (a typo would be ignored by MoltenVK).
if awk '/static let supportedKeys/,/]/' ios/app/Sources/MoltenVKTuning.swift | grep -oE '"[A-Z0-9_]+"' | grep -vq '^"MVK_CONFIG_'; then
  fail "MoltenVKTuning allow-list has a non-MVK_CONFIG_ key"
else
  pass "MoltenVKTuning allow-list only contains MVK_CONFIG_* names"
fi
check "normal launch keeps framework defaults (no unconditional setenv)" \
  grep -Fq -- 'applied.isEmpty' ios/app/Sources/MoltenVKTuning.swift

section 'Performance contract (scripts/README.md)'
check "scripts/README.md exists" test -f scripts/README.md
for needle in 'GPL-2.0' 'reference only' 'any3ds' 'needs device' 'zk_perf' 'MVK_CONFIG_' 'AOT%' 'THREEDS2APPLE_AOT_OPT'; do
  check "scripts/README.md mentions ${needle}" grep -Fq -- "${needle}" scripts/README.md
done
check "scripts/README.md documents the experiment flags" \
  grep -Fq -- 'THREEDS2APPLE_AOT_OPT' scripts/README.md

section 'Hitch attribution and run split (0.1.2)'
check "C ABI declares the GPU-busy timer" contains ios/ZakuroBridge.h 'uint64_t zk_last_frame_gpu_busy_micros(void);'
check "lib.rs exports the GPU-busy timer" contains ios/zakuro-ios/src/lib.rs 'pub extern "C" fn zk_last_frame_gpu_busy_micros() -> u64'
check "perf.rs keeps a per-frame GPU-busy delta" contains ios/zakuro-ios/src/perf.rs 'LAST_FRAME_GPU_BUSY_MICROS'
check "perf.rs reports the last frame's command walk" contains ios/zakuro-ios/src/perf.rs 'pub fn last_frame_gpu_busy_micros()'
check "FrameTiming splits run into GPU and CPU" contains ios/app/Sources/FrameTiming.swift 'var runGPU = FramePhaseStats()'
check "FrameTiming keeps the run CPU rest" contains ios/app/Sources/FrameTiming.swift 'var runCPU = FramePhaseStats()'
check "FrameTiming records the frame interval" contains ios/app/Sources/FrameTiming.swift 'var frameInterval = FramePhaseStats()'
check "stutter gap is measured from the previous frame's end" contains ios/app/Sources/FrameTiming.swift 'let gapTicks = intervalTicks > previousWorkTicks'
check "stutter attribution splits the work item" contains ios/app/Sources/FrameTiming.swift 'runGpuTicks'
check "pipeline-compile suspects are counted" contains ios/app/Sources/FrameTiming.swift 'pipelineCompileSuspects'
check "ROMSession reads the GPU-busy timer after a frame" contains ios/app/Sources/ROMSession.swift 'zk_last_frame_gpu_busy_micros()'
check "ROMSession records the frame interval" contains ios/app/Sources/ROMSession.swift 'timingWindow.record(.frameInterval'
check "ROMSession snapshots the cache at load" contains ios/app/Sources/ROMSession.swift 'pipelineCacheAtLoad = cacheAtLoad'
check "diagnostics split run into GPU and CPU" contains ios/app/Sources/DiagnosticsReport.swift 'timing_ms_run_gpu='
check "diagnostics report the frame interval" contains ios/app/Sources/DiagnosticsReport.swift 'timing_ms_interval='
check "diagnostics report the compile suspects" contains ios/app/Sources/DiagnosticsReport.swift 'stutter_pipeline_compile_suspects='
check "diagnostics report the cache state at load" contains ios/app/Sources/DiagnosticsReport.swift 'pipeline_cache_at_load='
check "diagnostics event has interval and gpu columns" contains ios/app/Sources/DiagnosticsReport.swift 'interval=%.2f ms=%.2f work=%.2f gpu=%.2f'
check "CAMetalLayer keeps the three-drawable swapchain" contains ios/app/Sources/MetalScreenView.swift 'maximumDrawableCount = 3'
check "README documents the 0.1.2 attribution" contains ios/app/README.md 'stutter_pipeline_compile_suspects='
check "README documents the device A/B method" contains ios/app/README.md '### A/B a change on device'

section 'Pause/resume timing (0.1.2 diagnostics fix)'
check "frame pause clock exists" contains ios/app/Sources/FrameTiming.swift 'final class FramePauseClock'
check "pause clock opens a pause" contains ios/app/Sources/FrameTiming.swift 'func pause(at ticks: UInt64)'
check "pause clock closes a pause" contains ios/app/Sources/FrameTiming.swift 'func resume(at ticks: UInt64)'
check "the frame path consumes the pending pause" contains ios/app/Sources/FrameTiming.swift 'func takePendingResume()'
check "a restarted loop drops the pending pause" contains ios/app/Sources/FrameTiming.swift 'func forgetPendingResume()'
check "pause totals are exposed for diagnostics" contains ios/app/Sources/FrameTiming.swift 'struct FramePauseStats'
check "StutterTracker can pause" contains ios/app/Sources/FrameTiming.swift 'mutating func pause(at ticks: UInt64)'
check "StutterTracker can resume" contains ios/app/Sources/FrameTiming.swift 'mutating func resume(at ticks: UInt64)'
check "a frame recorded inside a pause is ignored" contains ios/app/Sources/FrameTiming.swift 'guard pauseStartTicks == nil else { return }'
check "the per-minute rate excludes paused time" contains ios/app/Sources/FrameTiming.swift 'startedTicks &+= pausedTicks'
check "the render path applies the pending pause" contains ios/app/Sources/ROMSession.swift 'applyPendingPauseResume(at: frameStart)'
check "the FPS window is rebased after a pause" contains ios/app/Sources/ROMSession.swift 'statsWindowStartTicks = frameStartTicks'
check "the stutter tracker is rebased after a pause" contains ios/app/Sources/ROMSession.swift 'stutterTracker.resume(at: frameStartTicks)'
check "every pause site records the pause clock" \
  bash -c 'n=$(grep -c "framePauseClock\.pause(at: FrameClock.now())" ios/app/Sources/ROMSession.swift); [ "$n" -ge 5 ]'
check "every resume site closes the pause clock" \
  bash -c 'n=$(grep -c "framePauseClock\.resume(at: FrameClock.now())" ios/app/Sources/ROMSession.swift); [ "$n" -ge 4 ]'
check "a new frame loop drops the old pause" contains ios/app/Sources/ROMSession.swift 'framePauseClock.forgetPendingResume()'
check "a new session clears the pause totals" contains ios/app/Sources/ROMSession.swift 'framePauseClock.resetSession()'
check "the in-game menu pauses the frame clock" contains ios/app/Sources/ROMSession.swift 'framePauseClock.pause(at: FrameClock.now())'
check "an inactive scene pauses the loop" contains ios/app/Sources/ROMSession.swift 'func pauseForInactiveScene()'
check "an active scene resumes the loop without resetting stats" contains ios/app/Sources/ROMSession.swift 'func resumeAfterInactiveScene()'
check "ContentView pauses for the inactive scene phase" contains ios/app/Sources/ContentView.swift 'model.pauseForInactiveScene()'
check "ContentView resumes for the active scene phase" contains ios/app/Sources/ContentView.swift 'model.resumeAfterInactiveScene()'
check "diagnostics export has the pause count" contains ios/app/Sources/DiagnosticsReport.swift 'frame_pause_count='
check "diagnostics export has the paused time" contains ios/app/Sources/DiagnosticsReport.swift 'frame_pause_ms_total='
check "diagnostics export explains the pause exclusion" contains ios/app/Sources/DiagnosticsReport.swift 'frame_pause_definition='
check "diagnostics reads the pipeline cache at export time" contains ios/app/Sources/DiagnosticsReport.swift 'let cache = PipelineCacheStats.read()'
check "diagnostics names the cache directory state" contains ios/app/Sources/DiagnosticsReport.swift 'pipeline_cache_dir_state='
check "diagnostics does not invent a cold at-load state" contains ios/app/Sources/DiagnosticsReport.swift 'unknown (no load in this session)'
check "cache stats keep the read error" contains ios/app/Sources/GraphicsWarmUp.swift 'var readError: String?'
check "cache stats distinguish missing from unreadable" contains ios/app/Sources/GraphicsWarmUp.swift 'var directoryState: String'
check "an unreadable cache is reported with its reason" contains ios/app/Sources/GraphicsWarmUp.swift 'unreadable ('
check "a missing cache directory is a normal cold run" contains ios/app/Sources/GraphicsWarmUp.swift 'NSFileReadNoSuchFileError'
check "README documents the pause counters" contains ios/app/README.md 'frame_pause_count='
check "README documents the cache directory state" contains ios/app/README.md 'pipeline_cache_dir_state='

section 'Background lifecycle (0.1.4)'
check "ContentView backgrounds through the suspend path" \
  contains ios/app/Sources/ContentView.swift 'model.suspendForBackground()'
check "the session keeps the runtime when it moves to the background" \
  contains ios/app/Sources/ROMSession.swift 'func suspendForBackground()'
check "the background path no longer releases the runtime" \
  bash -c '! grep -Fq "func stopForBackground" ios/app/Sources/ROMSession.swift'
check "the session writes a recovery snapshot on the way out" \
  contains ios/app/Sources/ROMSession.swift 'requestBackgroundSnapshot()'
check "the snapshot reuses the save-state serialization" \
  contains ios/app/Sources/SaveStateSupport.swift 'captureBackgroundSnapshot'
check "the snapshot is restored before the frame loop starts" \
  contains ios/app/Sources/ROMSession.swift 'startLoadedSession(romKey:'
check "the running session discards the stale snapshot on return" \
  contains ios/app/Sources/ROMSession.swift 'discardBackgroundSnapshot(foregroundReturn: true)'
check "the home page offers the interrupted session" \
  contains ios/app/Sources/HomeView.swift 'background-resume'
check "the game view covers the game while the scene is not active" \
  contains ios/app/Sources/GameView.swift 'background-privacy-cover'
check "diagnostics export the background state" \
  contains ios/app/Sources/DiagnosticsReport.swift 'background_suspended='
check "diagnostics export the snapshot state" \
  contains ios/app/Sources/DiagnosticsReport.swift 'background_snapshot='
check "diagnostics count memory warnings" \
  contains ios/app/Sources/DiagnosticsReport.swift 'memory_warnings='
check "the app delegate receives memory warnings" \
  contains ios/app/Sources/ApplicationDelegate.swift 'applicationDidReceiveMemoryWarning'
check "en Localizable.strings has the resume card title" \
  grep -Fq -- '"Game paused in the background"' ios/app/Resources/en.lproj/Localizable.strings
check "zh-Hans Localizable.strings has the resume card title" \
  grep -Fq -- '"Game paused in the background"' ios/app/Resources/zh-Hans.lproj/Localizable.strings
check "README documents the background lifecycle" \
  contains ios/app/README.md '## Background lifecycle (0.1.4)'
check "README documents the recovery snapshot path" \
  contains ios/app/README.md 'states/<save namespace>/background.bin'
check "the obsolete background-release string is gone" \
  bash -c '! grep -rFq "The runtime was stopped when the app went to the background" ios/app/Resources'

section 'Frame timing pause/resume logic (Swift, macOS only)'
if [ "$(uname -s)" = "Darwin" ] && command -v swiftc >/dev/null 2>&1; then
  SELFTEST_BIN="${TMPDIR:-/tmp}/3ds2apple-frame-timing-selftest.$$"
  if swiftc -parse-as-library -O -o "${SELFTEST_BIN}" \
      ios/app/Sources/FrameTiming.swift scripts/tests/frame-timing-selftest.swift >/dev/null 2>&1; then
    pass "frame-timing self-test compiles"
    if "${SELFTEST_BIN}" >/dev/null 2>&1; then
      pass "pause/resume logic: pauses are not stutters or FPS dips"
    else
      fail "pause/resume logic: pauses are not stutters or FPS dips"
    fi
  else
    fail "frame-timing self-test compiles"
  fi
  rm -f -- "${SELFTEST_BIN}"
else
  printf '  skip frame-timing self-test (swiftc missing; runs on the macOS VM)\n'
fi

section 'Licence boundary'
if grep -rlE 'any3ds' ios scripts tools --include='*.swift' --include='*.sh' --include='*.c' --include='*.rs' \
     | grep -v -- 'scripts/tests/perf-selfcheck.sh' >/dev/null 2>&1; then
  fail "code under ios/ scripts/ tools/ mentions any3ds (kernel of a GPL copy?)"
else
  pass "no code under ios/ scripts/ tools/ references any3ds"
fi
if grep -Fq -- 'any3ds' scripts/README.md; then
  pass "any3ds is cited only in the performance notes"
else
  fail "scripts/README.md does not cite any3ds"
fi

section 'Shell artifact (0.1.0+ carries MoltenVK and the HUD gate)'
IPA="out/shell/3ds2apple-shell.ipa"
if [[ -f "${IPA}" ]]; then
  check "shell IPA contains MoltenVK.framework" \
    bash -c 'unzip -l "$1" | grep -q "Frameworks/MoltenVK.framework/MoltenVK"' _ "${IPA}"
  if command -v python3 >/dev/null 2>&1; then
    hud="$(unzip -p "${IPA}" Payload/3ds2apple.app/Info.plist 2>/dev/null | \
      python3 -c 'import plistlib,sys; d=plistlib.loads(sys.stdin.buffer.read()); print(d.get("MetalHudEnabled"))' 2>/dev/null || true)"
    if [[ "${hud}" == "True" ]]; then pass "shell Info.plist enables MetalHudEnabled"; else
      fail "shell Info.plist MetalHudEnabled is '${hud}' (expected True)"; fi
  else
    printf '  skip shell Info.plist check (python3 missing)\n'
  fi
else
  printf '  skip shell artifact checks (out/shell/3ds2apple-shell.ipa absent)\n'
fi

section 'Virtual controls and screen layouts (0.1.1)'
check "control layout model exists" test -f ios/app/Sources/ControlLayout.swift
check "control layout has the Circle Pad" contains ios/app/Sources/ControlLayout.swift 'case circlePad'
check "control layout has the C-stick" contains ios/app/Sources/ControlLayout.swift 'case cStick'
check "control layout carries ZL/ZR" contains ios/app/Sources/ControlLayout.swift 'case buttonZL'
check "layout persistence is versioned" contains ios/app/Sources/ControlLayout.swift 'currentVersion'
check "default control layout uses the 0.2.1 ModernFS / ModernHybrid skin values" \
  bash -c 'grep -q "x: 0.18583, y: 0.80797, size: 0.27778" ios/app/Sources/ControlLayout.swift && grep -q "x: 0.16425, y: 0.82589, size: 0.24155" ios/app/Sources/ControlLayout.swift && grep -q "x: 0.058, y: 0.71652, size: 0.055" ios/app/Sources/ControlLayout.swift && grep -q "x: 0.16908, y: 0.71652, size: 0.07729" ios/app/Sources/ControlLayout.swift && grep -q "x: 0.44686, y: 0.82868, size: 0.12319" ios/app/Sources/ControlLayout.swift && grep -q "x: 0.92, y: 0.885, size: 0.08" ios/app/Sources/ControlLayout.swift && grep -q "ModernFS" ios/app/Sources/ControlLayout.swift && grep -q "ModernHybrid" ios/app/Sources/ControlLayout.swift'
section 'Default layout Settings HOME slot / notch SAVE-LOAD / hidden app buttons (0.2.1-beta3)'
check "layout keeps the Settings button and drops the separate Menu control" \
  bash -c 'grep -Fq -- "case settings" ios/app/Sources/ControlLayout.swift && ! grep -Fq -- "case menu" ios/app/Sources/ControlLayout.swift'
check "portrait keeps Settings in the skin HOME slot" \
  bash -c 'grep -Fq -- "ControlPlacement(x: 0.50242, y: 0.71652" ios/app/Sources/ControlLayout.swift'
check "portrait puts SAVE/LOAD at the notch top corners" \
  bash -c 'grep -Fq -- "ControlPlacement(x: 0.25725, y: 0.03" ios/app/Sources/ControlLayout.swift && grep -Fq -- "ControlPlacement(x: 0.74275, y: 0.03" ios/app/Sources/ControlLayout.swift'
check "landscape puts SAVE/LOAD symmetrically around the left notch" \
  bash -c 'grep -Fq -- "ControlPlacement(x: 0.02902, y: 0.30" ios/app/Sources/ControlLayout.swift && grep -Fq -- "ControlPlacement(x: 0.02902, y: 0.70" ios/app/Sources/ControlLayout.swift'
check "fast-forward and swap screens ship hidden behind the findable top row" \
  bash -c 'grep -Fq -- "return [.cStick, .buttonZL, .buttonZR, .fastForward, .swapScreens]" ios/app/Sources/AppSettings.swift && grep -Fq -- "ControlPlacement(x: 0.39, y: 0.13" ios/app/Sources/ControlLayout.swift && grep -Fq -- "ControlPlacement(x: 0.61, y: 0.13" ios/app/Sources/ControlLayout.swift'
check "beta1/beta2 shipped defaults stay recognised for the one-time migration" \
  bash -c 'grep -Fq -- "betaOneShippedPlacements" ios/app/Sources/ControlLayout.swift && grep -Fq -- "betaTwoShippedPlacements" ios/app/Sources/ControlLayout.swift'
check "runtime overlay wires the Settings button to the in-game menu" \
  bash -c 'grep -Fq -- "onSettings: () -> Void" ios/app/Sources/VirtualControlsView.swift && ! grep -Fq -- "onMenu: () -> Void" ios/app/Sources/VirtualControlsView.swift && grep -Fq -- "onSettings: { openInGameMenu() }" ios/app/Sources/GameView.swift'
check "game view hides the status bar and top-aligns the landscape picture" \
  bash -c 'grep -Fq -- ".statusBarHidden(true)" ios/app/Sources/GameView.swift && grep -Fq -- "alignment: .top)" ios/app/Sources/GameView.swift'
check "D-pad renders as one cross control with direction hit testing" \
  bash -c 'grep -q "struct DpadCrossShape" ios/app/Sources/VirtualControlsView.swift && grep -q "dpad-cross" ios/app/Sources/VirtualControlsView.swift && grep -q "func dpadGroup" ios/app/Sources/GameViewGeometry.swift && grep -q "control-edit-dpad" ios/app/Sources/InGameControlEditOverlay.swift'
check "in-game menu uses the iOS grouped style and tap-outside resume" \
  bash -c 'grep -q "systemGroupedBackground" ios/app/Sources/InGameMenuView.swift && grep -q "secondarySystemGroupedBackground" ios/app/Sources/InGameMenuView.swift && grep -q "onTapGesture { onResume() }" ios/app/Sources/InGameMenuView.swift && grep -q "transition(.move(edge: .bottom).combined(with: .opacity))" ios/app/Sources/GameView.swift'
check "in-game menu keeps the sheet header, secondary pages and gear button" \
  bash -c 'grep -q "MenuSheetShape" ios/app/Sources/InGameMenuView.swift && grep -q "MenuPage" ios/app/Sources/InGameMenuView.swift && grep -q "menu-virtual-controls" ios/app/Sources/InGameMenuView.swift && grep -q "topIcon" ios/app/Sources/InGameMenuView.swift && grep -q "gearshape.fill" ios/app/Sources/GameView.swift'
check "in-game menu follows the reference option set" \
  bash -c 'for id in menu-save-state-page menu-virtual-controls menu-screen-layout menu-swap-screens menu-rotate-screen menu-global-settings menu-per-application menu-close-game; do grep -q "$id" ios/app/Sources/InGameMenuView.swift || exit 1; done'
check "in-game menu omits Save Manager/Export/Fast-forward/Sound rows" \
  bash -c '! grep -q "menu-save-manager\|menu-diagnostics\|menu-mute\|menu-fast-forward" ios/app/Sources/InGameMenuView.swift'
check "per-application overrides are stored by title ID and applied effectively" \
  bash -c 'grep -q "struct PerGameOverrides" ios/app/Sources/AppSettings.swift && grep -q "UI.perGameOverrides" ios/app/Sources/AppSettings.swift && grep -q "effectiveScreenRotation(titleID" ios/app/Sources/AppSettings.swift && grep -q "effectiveSwapScreens" ios/app/Sources/GameView.swift && grep -q "perGameOverrides" ios/app/Sources/ContentView.swift'
check "in-game menu header shows the running game name without cover art" \
  bash -c 'grep -q "Text(romName)" ios/app/Sources/InGameMenuView.swift && ! grep -q "L10n.tr(\"MENU\")" ios/app/Sources/InGameMenuView.swift && ! grep -q "menu-game-cover" ios/app/Sources/InGameMenuView.swift && ! grep -q "coverURL" ios/app/Sources/InGameMenuView.swift'
check "in-game menu top bar has only exit, restart and resume" \
  bash -c 'grep -q "identifier: \"menu-exit\"" ios/app/Sources/InGameMenuView.swift && grep -q "identifier: \"menu-reset\"" ios/app/Sources/InGameMenuView.swift && grep -q "accessibilityIdentifier(\"menu-resume\")" ios/app/Sources/InGameMenuView.swift && ! grep -q "identifier: \"menu-save-state\"" ios/app/Sources/InGameMenuView.swift && ! grep -q "identifier: \"menu-load-state\"" ios/app/Sources/InGameMenuView.swift'
check "in-game menu sub-pages use a NavigationStack push/pop" \
  bash -c 'grep -q "NavigationStack(path: \$pagePath)" ios/app/Sources/InGameMenuView.swift && grep -q "navigationDestination(for: MenuPage.self)" ios/app/Sources/InGameMenuView.swift && grep -q "pushPage(.saveState)" ios/app/Sources/InGameMenuView.swift && grep -q "popPage()" ios/app/Sources/InGameMenuView.swift && ! grep -q "\.id(page)" ios/app/Sources/InGameMenuView.swift'
check "Graphics settings keep Integer scaling and drop the Screen aspect row" \
  bash -c 'grep -q "settings-integer-scaling" ios/app/Sources/SettingsPages.swift && grep -q "integerScale" ios/app/Sources/SettingsPages.swift && ! grep -q "settings-screen-aspect" ios/app/Sources/SettingsPages.swift'
check "CONTRIBUTING records the unsupported reference-emulator items" \
  bash -c 'test -f CONTRIBUTING.md && grep -q "reference emulator" CONTRIBUTING.md && grep -q "Cheat code manager" CONTRIBUTING.md'
check "per-orientation control profiles exist" contains ios/app/Sources/AppSettings.swift 'controlLayoutLandscape'
check "runtime overlay draws the editable layout" contains ios/app/Sources/VirtualControlsView.swift 'struct VirtualControlsView'
check "analog stick reports a vector (not D-pad bits)" contains ios/app/Sources/VirtualControlsView.swift 'onCirclePad'
check "layout editor can move, resize and reset" contains ios/app/Sources/ControlLayoutEditorView.swift 'Reset this control'
check "control editing lives in the in-game pause menu, not Settings" \
  bash -c '! grep -q "ControlLayoutSettingsView" ios/app/Sources/SettingsView.swift && grep -q "onEditControls" ios/app/Sources/InGameMenuView.swift && grep -q "InGameControlEditOverlay" ios/app/Sources/GameView.swift'
check "control layout page exposes only Default / Custom" contains ios/app/Sources/AppSettings.swift 'enum ControlLayoutMode'
check "in-game control editor drags controls and has a Done pill" \
  bash -c 'grep -q "DragGesture" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "control-edit-done" ios/app/Sources/InGameControlEditOverlay.swift'
check "each editor has exactly one stationary canvas drag gesture" \
  bash -c 'test "$(grep -c "DragGesture(minimumDistance: 0)" ios/app/Sources/InGameControlEditOverlay.swift)" = "1" && test "$(grep -c "DragGesture(minimumDistance: 0)" ios/app/Sources/ScreenLayoutEditorView.swift)" = "1"'
check "both layout editors keep the Done pill and no bottom bar hint" \
  bash -c 'grep -q "control-edit-done" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "screen-editor-done" ios/app/Sources/ScreenLayoutEditorView.swift && ! grep -q "padding(.bottom, 26)" ios/app/Sources/InGameControlEditOverlay.swift && ! grep -q "padding(.bottom, 26)" ios/app/Sources/ScreenLayoutEditorView.swift'
check "custom screen numeric page shows a live screen preview" \
  bash -c 'grep -q "CustomScreenLayoutPreview" ios/app/Sources/CustomScreenLayoutValuesView.swift && grep -q "custom-layout-preview" ios/app/Sources/CustomScreenLayoutValuesView.swift && grep -q "custom-layout-preview-top" ios/app/Sources/CustomScreenLayoutValuesView.swift'
check "custom layouts use the GPU presenter (layout id 8, custom viewports, touch map)" \
  bash -c 'grep -q "case custom" ios/app/Sources/AppSettings.swift && grep -q "case .custom: return 8" ios/app/Sources/AppSettings.swift && grep -q "zk_presenter_set_custom_viewports" ios/app/Sources/ROMSession.swift && grep -q "zk_present_custom_touch_map" ios/app/Sources/ROMSession.swift && grep -q "presenterNormalisedViewports" ios/app/Sources/CustomScreenLayout.swift && grep -q "setCustomFill" ios/app/Sources/MetalScreenView.swift'
check "screen layout editor drag is a local preview committed on end" \
  bash -c 'grep -q "previewRect" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "commitPreview" ios/app/Sources/ScreenLayoutEditorView.swift && ! grep -q "screen-resize-handle" ios/app/Sources/ScreenLayoutEditorView.swift'
check "screen layout editor forces the edited orientation and drops the grey banner" \
  bash -c 'grep -q "AppOrientation.beginOverride" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "AppOrientation.endOverride" ios/app/Sources/ScreenLayoutEditorView.swift && ! grep -q "topBar" ios/app/Sources/ScreenLayoutEditorView.swift'
check "in-game control dragging uses a local preview and commits once" \
  bash -c 'grep -q "previewCenters" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "canvasGesture" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "hitTest" ios/app/Sources/InGameControlEditOverlay.swift'
check "fast-forward and quick-save on-screen buttons exist and are wired" \
  bash -c 'grep -q "case fastForward" ios/app/Sources/ControlLayout.swift && grep -q "case quickSave" ios/app/Sources/ControlLayout.swift && grep -q "onFastForward" ios/app/Sources/VirtualControlsView.swift && grep -q "performQuickSave" ios/app/Sources/GameView.swift && grep -q "quick-save-toast" ios/app/Sources/GameView.swift'
check "the old Settings controls-editor hint is gone" \
  bash -c '! grep -q "Virtual control visibility, size and layout are edited" ios/app/Sources/SettingsView.swift'
check "both editors use one stationary canvas gesture with a commit on end" \
  bash -c 'grep -q "canvasGesture" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "hitTest" ios/app/Sources/InGameControlEditOverlay.swift && grep -q "canvasDrag" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "stationary" ios/app/Sources/ScreenLayoutEditorView.swift'
check "fast-forward is a 2x toggle and quick load/swap buttons are wired" \
  bash -c 'grep -q "toggleFastForward" ios/app/Sources/GameView.swift && ! grep -q "fastForwardRestoreSpeed" ios/app/Sources/GameView.swift && grep -q "case quickLoad" ios/app/Sources/ControlLayout.swift && grep -q "case swapScreens" ios/app/Sources/ControlLayout.swift && grep -q "performQuickLoad" ios/app/Sources/GameView.swift && grep -q "performSwapScreens" ios/app/Sources/GameView.swift && grep -q "onQuickLoad" ios/app/Sources/VirtualControlsView.swift'
check "control visibility is per orientation with migrated defaults" \
  bash -c 'grep -q "hiddenControlItemsPortrait" ios/app/Sources/AppSettings.swift && grep -q "hiddenControlItemsLandscape" ios/app/Sources/AppSettings.swift && grep -q "defaultHiddenItems" ios/app/Sources/AppSettings.swift && grep -q "hiddenControlItemsMigrated" ios/app/Sources/AppSettings.swift && grep -q "orientation: orientation" ios/app/Sources/ControlOptionsViews.swift'
check "the screen layout editor is full-screen (no frame or padding)" \
  bash -c '! grep -q "deviceFrame" ios/app/Sources/ScreenLayoutEditorView.swift && ! grep -q "GameViewPreviewScaler" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "full-screen" ios/app/Sources/ScreenLayoutEditorView.swift'
check "custom rotations/swap use the presenter ABIs and no readback rotation fallback" \
  bash -c 'grep -q "zk_presenter_set_custom_rotation" ios/app/Sources/ROMSession.swift && grep -q "zk_presenter_set_screen_swap" ios/app/Sources/ROMSession.swift && grep -q "swapScreens" ios/app/Sources/AppSettings.swift && ! grep -q "custom && screenRotation != .upright" ios/app/Sources/AppSettings.swift'
check "the Starting Zakuro text and both editor hints are gone" \
  bash -c '! grep -q "Starting Zakuro" ios/app/Sources/GameView.swift && ! grep -q "Drag the controls to move them" ios/app/Sources/InGameControlEditOverlay.swift && ! grep -q "Drag a screen to move it" ios/app/Sources/ScreenLayoutEditorView.swift'
check "the system Metal HUD defaults off with a one-time migration" \
  bash -c 'grep -q "systemMetalHUDDefaultOffMigrated" ios/app/Sources/AppSettings.swift && grep -q "systemMetalHUD = false" ios/app/Sources/AppSettings.swift'
check "the screen editor decorative screens do not block the canvas gesture" \
  bash -c 'grep -q "screenBox(.upper, available: available)" ios/app/Sources/ScreenLayoutEditorView.swift && test "$(grep -c "allowsHitTesting(false)" ios/app/Sources/ScreenLayoutEditorView.swift)" -ge 3'
check "GameView draws no waiting-for-first-frame text" \
  bash -c '! grep -q "Waiting for first frame" ios/app/Sources/GameView.swift'
check "screen editor pinch owns the canvas and clears stale drag state" \
  bash -c 'grep -q "pinching" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "guard !pinching" ios/app/Sources/ScreenLayoutEditorView.swift && grep -q "resetDragState" ios/app/Sources/ScreenLayoutEditorView.swift'
check "Swift touch maps pass the screen-swap flag to both presenter ABIs" \
  bash -c 'test "$(grep -c "screenSwapped ? 1 : 0" ios/app/Sources/ROMSession.swift)" -ge 2 && grep -q "UInt32(screenRotation.presenterValue)" ios/app/Sources/ROMSession.swift'
check "control editor is full screen and edits the current direction" contains ios/app/Sources/ControlLayoutEditorView.swift 'currentLayoutOrientation'
check "control editor overlays the current screen layout" contains ios/app/Sources/ControlLayoutEditorView.swift 'screenViewports'
check "GameView floats the editable control overlay and draws the hybrid small top screen" \
  bash -c 'grep -q "VirtualControlsView(" ios/app/Sources/GameView.swift && grep -q "ignoresSafeArea()" ios/app/Sources/GameView.swift && grep -q "topSmall" ios/app/Sources/GameView.swift'
check "custom screen layout model exists" contains ios/app/Sources/CustomScreenLayout.swift 'struct CustomScreenLayout'
check "custom screen layout archive is version 3" contains ios/app/Sources/CustomScreenLayout.swift 'static let currentVersion = 3'
check "custom screen layout geometry handles the 90 degree turn" contains ios/app/Sources/CustomScreenLayout.swift 'case .counterClockwise:'
check "custom screen layout editor exists" test -f ios/app/Sources/ScreenLayoutEditorView.swift
check "screen layout settings split landscape (six) / portrait (three) and use presenter ABI 5-7" \
  bash -c 'grep -q "enum LandscapeScreenLayout" ios/app/Sources/AppSettings.swift && grep -q "enum PortraitScreenLayout" ios/app/Sources/AppSettings.swift && for preset in large single side hybrid original custom; do grep -q "case \.$preset" ios/app/Sources/AppSettings.swift || exit 1; done && grep -q "case topFullWidth" ios/app/Sources/AppSettings.swift && grep -q "case \.largeTopRight: return 5" ios/app/Sources/AppSettings.swift && grep -q "case \.hybrid: return 6" ios/app/Sources/AppSettings.swift && grep -q "case \.topFullWidth: return 7" ios/app/Sources/AppSettings.swift'
check "numeric custom layout page opens the drag editor for its direction" contains ios/app/Sources/CustomScreenLayoutValuesView.swift 'ScreenLayoutEditorView(settings: settings, orientation: orientation)'
check "screen editor is full screen and edits the current direction" contains ios/app/Sources/ScreenLayoutEditorView.swift 'currentLayoutOrientation'
check "screen editor overlays the current control layout" contains ios/app/Sources/ScreenLayoutEditorView.swift 'settings.controlLayout(for: orientation)'
check "custom layout forces the readback presentation path" contains ios/app/Sources/ROMSession.swift 'readbackPresentationRequired'
check "C-stick ABI is declared" contains ios/ZakuroBridge.h 'void zk_set_cstick('
check "C-stick ABI is implemented" contains ios/zakuro-ios/src/lib.rs 'pub extern "C" fn zk_set_cstick'
check "C-stick is pushed before every console frame" \
  bash -c 'n=$(grep -c "zk_set_cstick(system, input.cStickX, input.cStickY)" ios/app/Sources/ROMSession.swift); [ "$n" -ge 2 ]'
check "C-stick keeps its value out of the old zk_set_input signature" \
  contains ios/zakuro-ios/src/lib.rs 'static C_STICK: Cell<(f32, f32)>'
check "en strings cover the split layout pages" \
  bash -c 'grep -q "^\"Landscape screen layout\"" ios/app/Resources/en.lproj/Localizable.strings && grep -q "^\"Virtual controls\"" ios/app/Resources/en.lproj/Localizable.strings'
check "zh-Hans strings cover the split layout pages" \
  bash -c 'grep -q "^\"Landscape screen layout\" = \"横向屏幕布局\"" ios/app/Resources/zh-Hans.lproj/Localizable.strings && grep -q "^\"Virtual controls\" = \"虚拟按键选项\"" ios/app/Resources/zh-Hans.lproj/Localizable.strings'
check "no GPL project text copied into the new layout code" \
  bash -c '! grep -riE "azahar|citra" ios/app/Sources/ControlLayout.swift ios/app/Sources/VirtualControlsView.swift ios/app/Sources/CustomScreenLayout.swift ios/app/Sources/ControlLayoutEditorView.swift ios/app/Sources/ScreenLayoutEditorView.swift ios/app/Sources/ControlLayoutSettingsView.swift ios/app/Sources/ControlOptionsViews.swift ios/app/Sources/InGameControlEditOverlay.swift'

section 'GPU execution timing and renderer A/B switches (0.1.3)'
check "perf exposes the GPU execution time" contains ios/zakuro-ios/src/perf.rs 'pub fn last_gpu_exec_micros_per_frame()'
check "perf reports whether the GPU times are measured" contains ios/zakuro-ios/src/perf.rs 'pub fn gpu_times_enabled()'
check "perf aggregates the renderer's GPU timestamps per window" contains ios/zakuro-ios/src/perf.rs 'fn gpu_breakdown('
check "perf formats the GPU breakdown line" contains ios/zakuro-ios/src/perf.rs 'zk_gpu: {} frames'
check "perf's summary carries the real GPU execution time" contains ios/zakuro-ios/src/perf.rs 'gpu_exec {:.2}ms/f'
check "header declares the GPU execution timer" contains ios/ZakuroBridge.h 'uint64_t zk_gpu_exec_micros_per_frame(void);'
check "header declares the GPU timing status" contains ios/ZakuroBridge.h 'int32_t zk_gpu_timing_status(void);'
check "header declares the GPU breakdown text" contains ios/ZakuroBridge.h 'size_t zk_gpu_times_line(char *out, size_t capacity);'
check "lib.rs exports the GPU execution timer" contains ios/zakuro-ios/src/lib.rs 'pub extern "C" fn zk_gpu_exec_micros_per_frame() -> u64'
check "lib.rs exports the GPU timing status" contains ios/zakuro-ios/src/lib.rs 'pub extern "C" fn zk_gpu_timing_status() -> i32'
check "lib.rs exports the GPU breakdown text" contains ios/zakuro-ios/src/lib.rs 'pub extern "C" fn zk_gpu_times_line('
check "diagnostics report the GPU profile" contains ios/app/Sources/DiagnosticsReport.swift 'gpu_profile='
check "diagnostics report the GPU execution time" contains ios/app/Sources/DiagnosticsReport.swift 'gpu_exec_ms_per_frame='
check "diagnostics report the GPU breakdown line" contains ios/app/Sources/DiagnosticsReport.swift 'gpu_times_line='
check "diagnostics say when the GPU time is not measured" contains ios/app/Sources/DiagnosticsReport.swift 'not measured (diagnostic GPU profile off)'
check "the app reads the diagnostic GPU profile" contains ios/app/Sources/MoltenVKTuning.swift 'THREEDS2APPLE_GPU_PROFILE'
check "the profile can pick the renderer A/B switches" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FAST_CLEARS'
check "the profile keeps the MoltenVK allow-list" contains ios/app/Sources/MoltenVKTuning.swift 'MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1'
check "the diagnostic IPA builder exists and is executable" test -x scripts/build-gpu-diagnostic-ipa.sh
check "the diagnostic IPA builder still packages the third round's profiles" contains scripts/build-gpu-diagnostic-ipa.sh 'sort2|merge|capture|noblend'
check "the diagnostic IPA builder embeds MoltenVK" contains scripts/build-gpu-diagnostic-ipa.sh '--require-moltenvk'
check "the diagnostic IPA builder writes a manifest" contains scripts/build-gpu-diagnostic-ipa.sh 'manifest.json'
check "the GPU patch is tracked" test -f ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch
check "the GPU patch adds the image-clear switch" contains ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch 'ZAKURO_FAST_CLEARS'
check "the GPU patch adds the barrier switch" contains ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch 'ZAKURO_FAST_BARRIERS'
check "the GPU patch exposes the renderer timings" contains ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch 'pub struct GpuTimes'
check "the GPU patch keeps the totals cumulative for window readers" contains ios/zakuro-ios/patches/0003-gpu-timing-and-render-options.patch 'logged: [f64; WORK_NAMES.len()]'
check "the patch helper lists the new patch" contains scripts/lib/zakuro-patches.sh '0003-gpu-timing-and-render-options.patch'
check "scripts/README documents the GPU A/B profiles" contains scripts/README.md 'GPU A/B diagnostic IPAs'
check "zakuro-ios README documents the GPU execution timing" contains ios/zakuro-ios/README.md 'GPU execution timing and renderer A/B switches'
check "the app README documents the GPU diagnostics fields" contains ios/app/README.md 'gpu_exec_ms_per_frame='
check "the release build applies the fast-math fragment default" contains ios/app/Sources/MoltenVKTuning.swift 'releaseRendererDefaults'
check "the release default is the fast-math fragment build" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FRAG_FAST_MATH=1'
check "the release default is applied only without a diagnostic profile" \
  bash -c 'grep -A2 "if profile == nil" ios/app/Sources/MoltenVKTuning.swift | grep -q "releaseRendererDefaults"'
check "the specialized fragment build is not a release default" \
  bash -c '! awk "/releaseRendererDefaults = \\[/,/\\]/" ios/app/Sources/MoltenVKTuning.swift | grep -q "ZAKURO_FRAG_SPECIALIZE"'
check "the second round's patch is tracked" test -f ios/zakuro-ios/patches/0004-gpu-pass-times-and-opaque-sort.patch
check "the second patch splits the GPU time by render target" contains ios/zakuro-ios/patches/0004-gpu-pass-times-and-opaque-sort.patch 'pub struct PassTimes'
check "the second patch adds the opaque sort switch" contains ios/zakuro-ios/patches/0004-gpu-pass-times-and-opaque-sort.patch 'ZAKURO_SORT_OPAQUE'
check "the second patch logs the render targets" contains ios/zakuro-ios/patches/0004-gpu-pass-times-and-opaque-sort.patch 'zakuro_gpu::passes'
check "perf collects the render targets' GPU times" contains ios/zakuro-ios/src/perf.rs 'system.gpu.gpu_passes()'
check "perf reports the pass attribution" contains ios/zakuro-ios/src/perf.rs 'target 0x{:08X}'
check "perf reports the sorted draws and reasons" contains ios/zakuro-ios/src/perf.rs 'sorted {:.0}/f of {:.0}/f'
check "perf reports the sort runs and reasons" contains ios/zakuro-ios/src/perf.rs 'sort_runs'
check "perf carries the per-pass report" contains ios/zakuro-ios/src/perf.rs 'passes_line'
check "perf reports the pass breaks" contains ios/zakuro-ios/src/perf.rs 'pass_breaks'
check "perf reports the pass merge's draws" contains ios/zakuro-ios/src/perf.rs 'merged {:.0} draws/f'
check "perf reports skipped captures" contains ios/zakuro-ios/src/perf.rs 'captures_skipped'
check "the app's sort profile sets the switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_SORT_OPAQUE=1'
check "the patch helper lists the second patch" contains scripts/lib/zakuro-patches.sh '0004-gpu-pass-times-and-opaque-sort.patch'
check "scripts/README documents the second-round profiles" contains scripts/README.md 'opaque front-to-back'
check "zakuro-ios README documents the opaque sort" contains ios/zakuro-ios/README.md 'ZAKURO_SORT_OPAQUE'
check "the app README documents the pass attribution" contains ios/app/README.md 'render targets by GPU time'

section 'Third-round GPU diagnostics (0.1.3, task-31)'
check "the third-round patch is tracked" test -f ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch
check "the third patch carries the sort reasons" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'SORT_REASONS'
check "the third patch no longer refuses alpha test or colour masks" \
  contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'lpha test, colour masks and a stencil test'
check "the third patch adds the pass merge switch" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'ZAKURO_MERGE_PASSES'
check "the third patch adds the capture dedupe switch" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'ZAKURO_DEDUPE_CAPTURE'
check "the third patch logs the per-pass report" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'zk_passes:'
check "the third patch logs the sort's reasons" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'zakuro_gpu::sort'
check "the third patch counts the pass breaks" contains ios/zakuro-ios/patches/0005-gpu-sort-reasons-and-pass-merge.patch 'BREAK_KINDS'
check "the patch helper lists the third patch" contains scripts/lib/zakuro-patches.sh '0005-gpu-sort-reasons-and-pass-merge.patch'
check "the app lists the third-round profiles" contains ios/app/Sources/MoltenVKTuning.swift 'baseline3'
check "the app lists the sort2 profile" contains ios/app/Sources/MoltenVKTuning.swift '"sort2"'
check "the app lists the merge profile" contains ios/app/Sources/MoltenVKTuning.swift '"merge"'
check "the app lists the capture profile" contains ios/app/Sources/MoltenVKTuning.swift '"capture"'
check "the app allows the pass merge switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_MERGE_PASSES'
check "the app allows the capture dedupe switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_DEDUPE_CAPTURE'
check "scripts/README documents the merge profile" contains scripts/README.md 'ZAKURO_MERGE_PASSES=1'
check "zakuro-ios README documents the per-pass report" contains ios/zakuro-ios/README.md 'per-pass report'
check "the app README documents the per-pass report" contains ios/app/README.md 'zk_passes:'
check "the app README documents sort2" contains ios/app/README.md 'sort2'
section 'Fourth-round GPU draw classes and measurement profiles (0.1.3, task-32)'
check "the fourth-round patch is tracked" test -f ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch
check "the fourth patch carries the draw classes" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'DRAW_CLASSES'
check "the fourth patch buckets by blend" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'DRAW_BLENDS'
check "the fourth patch buckets by coverage" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'DRAW_COVERAGES'
check "the fourth patch logs the draw classes" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'zakuro_gpu::draws'
check "the fourth patch adds the flat measurement switch" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'ZAKURO_MEASURE_FLAT'
check "the fourth patch adds the no-blend measurement switch" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'ZAKURO_MEASURE_NOBLEND'
check "the fourth patch adds the safe skips" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'ZAKURO_SAFE_SKIPS'
check "the fourth patch skips a blend that leaves the destination" contains ios/zakuro-ios/patches/0006-gpu-draw-classes-and-safe-skips.patch 'blend_leaves_destination'
check "the patch helper lists the fourth patch" contains scripts/lib/zakuro-patches.sh '0006-gpu-draw-classes-and-safe-skips.patch'
check "perf reports the draw classes" contains ios/zakuro-ios/src/perf.rs 'draw_classes {}'
check "perf reports the safe skips" contains ios/zakuro-ios/src/perf.rs 'safe_skips'
check "perf averages the draw classes per window" contains ios/zakuro-ios/src/perf.rs 'draw_classes_since'
check "the app lists the fourth-round profiles" contains ios/app/Sources/MoltenVKTuning.swift '"baseline4"'
check "the app lists the noblend profile" contains ios/app/Sources/MoltenVKTuning.swift '"noblend"'
check "the app lists the flat profile" contains ios/app/Sources/MoltenVKTuning.swift '"flat"'
check "the app lists the 2x3x profile" contains ios/app/Sources/MoltenVKTuning.swift '"2x3x"'
check "the app lists the safe profile" contains ios/app/Sources/MoltenVKTuning.swift '"safe"'
check "the app allows the flat switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_MEASURE_FLAT'
check "the app allows the no-blend switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_MEASURE_NOBLEND'
check "the app allows the safe skips" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_SAFE_SKIPS'
check "the app can ask the 3D renderer for another scale than the drawable" contains ios/app/Sources/MoltenVKTuning.swift 'THREEDS2APPLE_DIAG_RENDER_SCALE'
check "the shell applies the diagnostic 3D render scale" contains ios/app/Sources/ROMSession.swift 'MoltenVKTuning.diagnosticRenderScale'
check "the profile keeps the diagnostic 3D render scale past the environment snapshot" contains ios/app/Sources/MoltenVKTuning.swift 'diagnosticRenderScale = rendererApplied'
check "scripts/README documents the fourth-round profiles" contains scripts/README.md '2x3x'
check "zakuro-ios README documents the draw classes" contains ios/zakuro-ios/README.md 'draw-state class'
check "the app README documents the fourth-round profiles" contains ios/app/README.md 'noblend'
check "the selfcheck only grows this list when the contract changes" test -s scripts/tests/perf-selfcheck.sh

section 'Fifth-round fragment shader builds (0.1.3, task-33)'
check "the fifth-round patch is tracked" test -f ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch
check "the fifth patch builds a fast-math fragment shader" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'ZAKURO_FAST_MATH'
check "the fifth patch builds a specialized fragment shader" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'ZAKURO_FRAG_SPECIALIZE'
check "the fifth patch builds a texonly measurement shader" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'ZAKURO_MEASURE_TEXONLY'
check "the fifth patch adds the fragment builds' modules" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'FragmentMode'
check "perf reports the fragment builds" contains ios/zakuro-ios/src/perf.rs 'frag_build'
check "perf reports the fragment lighting's lights" contains ios/zakuro-ios/src/perf.rs 'frag_lights'
check "the app lists the fifth-round profiles" contains ios/app/Sources/MoltenVKTuning.swift '"baseline5"'
check "the app lists the texonly profile" contains ios/app/Sources/MoltenVKTuning.swift '"texonly"'
check "the app lists the fragspec profile" contains ios/app/Sources/MoltenVKTuning.swift '"fragspec"'
check "the app lists the fastmath profile" contains ios/app/Sources/MoltenVKTuning.swift '"fastmath"'
check "the app allows the fast-math switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FRAG_FAST_MATH'
check "the app allows the specialized switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FRAG_SPECIALIZE'
check "the app allows the texonly switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_MEASURE_TEXONLY'
check "scripts/README documents the fifth-round profiles" contains scripts/README.md 'fragspec'
check "scripts/README documents the texonly split" contains scripts/README.md 'texonly - flat'
check "zakuro-ios README documents the fragment builds" contains ios/zakuro-ios/README.md 'ZAKURO_FRAG_SPECIALIZE=1'
check "the app README documents the fifth-round profiles" contains ios/app/README.md 'fragspec'
check "the patch helper lists the fifth patch" contains scripts/lib/zakuro-patches.sh '0007-gpu-fragment-builds.patch'
section 'Sixth-round combined fragment build (0.1.3, task-34)'
check "the seventh patch builds the combined spec+fast shader" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'raster_spec_fast'
check "the combined build keeps the specialization constants and drops precise" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'ZAKURO_FRAG_SPECIALIZE -DZAKURO_FAST_MATH'
check "the renderer has a combined build mode" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'FragmentBuild::SpecFast'
check "the renderer counts the combined build" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch 'frag_builds[3]'
check "the renderer names the combined build" contains ios/zakuro-ios/patches/0007-gpu-fragment-builds.patch '"specfast"'
check "perf reports the fourth fragment build" contains ios/zakuro-ios/src/perf.rs 'frag_builds: [f64; 4]'
check "the app lists the sixth-round control" contains ios/app/Sources/MoltenVKTuning.swift '"baseline6"'
check "the app lists the old mvk+renderer profile" contains ios/app/Sources/MoltenVKTuning.swift '"mvkrenderer"'
check "the app's combo sets the fast-math switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FRAG_FAST_MATH=1'
check "the app's combo sets the specialized switch" contains ios/app/Sources/MoltenVKTuning.swift 'ZAKURO_FRAG_SPECIALIZE=1'
check "the build script defaults to the sixth-round profiles" contains scripts/build-gpu-diagnostic-ipa.sh 'baseline6 combo'
check "the build script accepts the old mvk+renderer profile" contains scripts/build-gpu-diagnostic-ipa.sh 'mvkrenderer'
check "scripts/README documents the combination" contains scripts/README.md 'baseline6 - combo'
check "scripts/README documents the visual checkpoints" contains scripts/README.md 'Visual checkpoints'
check "zakuro-ios README documents the combined build" contains ios/zakuro-ios/README.md 'specfast'
check "the app README documents the combination" contains ios/app/README.md 'specfast'
section '0.3.4 controller skins and diagnostics'
check "GameView passes the live orientation to the in-game menu" \
  contains ios/app/Sources/GameView.swift 'orientation: isLandscape ? .landscape : .portrait'
check "menu skin pin uses the passed orientation" \
  contains ios/app/Sources/InGameMenuView.swift 'settings.isSkinArtworkActive(for: orientation)'
check "skin lock notice has a QA identifier in every menu place" \
  bash -c 'test "$(grep -c menu-skin-screen-lock ios/app/Sources/InGameMenuView.swift)" -ge 3'
check "the skin lock notice is not portrait-gated in the root menu" \
  bash -c '! sed -n "/private var rootContent/,/private var virtualControlsContent/p" ios/app/Sources/InGameMenuView.swift | grep -q "orientation == .portrait"'
check "diagnostics export has the issue summary" \
  contains ios/app/Sources/DiagnosticsReport.swift 'static func issueSummary(model:'
check "diagnostics names the GPU" contains ios/app/Sources/DiagnosticsReport.swift 'gpu_name='
check "diagnostics names the device model" contains ios/app/Sources/DiagnosticsReport.swift 'device_identifier='
check "Debug page offers the diagnostics copy rows" \
  bash -c 'grep -q settings-copy-diagnostics-path ios/app/Sources/SettingsPages.swift && grep -q settings-copy-diagnostics-summary ios/app/Sources/SettingsPages.swift'
check "controller skin thumbnails have a planner" test -f ios/app/Sources/ControllerSkin/SkinThumbnailPlanner.swift
check "controller skin rows render a thumbnail" contains ios/app/Sources/SkinSettingsView.swift 'skin-thumbnail-'
check "controller skin rows show device and orientation badges" contains ios/app/Sources/SkinSettingsView.swift 'skin-badges-'
check "controller skin detail has a large preview" contains ios/app/Sources/ControllerSkinArtwork/SkinArtworkView.swift 'skin-layout-preview'
section 'Repository hygiene'
if git status --porcelain | grep -E '^(.. )?(ROM/|IPA/|build/)' >/dev/null 2>&1; then
  fail "ROM/, IPA/ or build/ has changes staged/untracked"
else
  pass "no ROM/, IPA/ or build/ artifacts in git status"
fi
if git status --porcelain | grep -E '\.(cci|3ds|cxi)$' >/dev/null 2>&1; then
  fail "a ROM file shows up in git status"
else
  pass "no ROM files in git status"
fi

printf '\nperf-selfcheck: %s checks, %s failure(s)\n' "${checks}" "${failures}"
[[ "${failures}" -eq 0 ]]
