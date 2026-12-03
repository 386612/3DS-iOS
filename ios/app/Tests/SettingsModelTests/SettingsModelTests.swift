//
//  SettingsModelTests.swift
//  SettingsModel unit tests (swiftc on the macOS VM; no simulator, no app)
//
//  Covers the 0.5.0-beta1 settings model: the console region/country/language
//  values the FFI takes, the system clock conversion, the birthday rules, the
//  internal-resolution choices (including the automatic whole-scale rule), the
//  small-screen placements, the texture dump paths and the custom texture pack
//  status reader.
//

import Foundation

func runSettingsModelTests() {
    runRegionTests()
    runCountryTests()
    runLanguageTests()
    runClockTests()
    runBirthdayTests()
    runTextureSamplingTests()
    runRenderResolutionTests()
    runSmallScreenPositionTests()
    runCameraTests()
    runCameraDeviceTests()
    runCameraDefaultTests()
    runCameraFrameMathTests()
    runCameraOrientationMappingTests()
    runAmiiboStoreTests()
    runSystemProfileTests()
    runSharedFontTests()
    runConsoleFontFileTests()
    runSnapshotTests()
    runTexturePackStatusTests()
}

// MARK: - Region

func runRegionTests() {
    tests.test("region values are the runtime ABI values") {
        tests.expectEqual(SystemRegion.auto.rawValue, 0)
        tests.expectEqual(SystemRegion.japan.rawValue, 1)
        tests.expectEqual(SystemRegion.usa.rawValue, 2)
        tests.expectEqual(SystemRegion.europe.rawValue, 3)
        tests.expectEqual(SystemRegion.australia.rawValue, 4)
        tests.expectEqual(SystemRegion.china.rawValue, 5)
        tests.expectEqual(SystemRegion.korea.rawValue, 6)
        tests.expectEqual(SystemRegion.taiwan.rawValue, 7)
        tests.expectEqual(SystemRegion.allCases.count, 8)
    }

    tests.test("region display values match the reference list") {
        tests.expectEqual(SystemRegion.auto.displayValue, "Auto")
        tests.expectEqual(SystemRegion.japan.displayValue, "JPN")
        tests.expectEqual(SystemRegion.usa.displayValue, "USA")
        tests.expectEqual(SystemRegion.europe.displayValue, "EUR")
        tests.expectEqual(SystemRegion.australia.displayValue, "AUS")
        tests.expectEqual(SystemRegion.china.displayValue, "CHN")
        tests.expectEqual(SystemRegion.korea.displayValue, "KOR")
        tests.expectEqual(SystemRegion.taiwan.displayValue, "TWN")
    }
}

// MARK: - Country

func runCountryTests() {
    tests.test("the country table has every console entry") {
        tests.expectEqual(SystemCountry.all.count, 133)
        tests.expectEqual(SystemCountry.all.first?.code, 1)
        tests.expectEqual(SystemCountry.all.first?.isoCode, "JP")
        tests.expectEqual(SystemCountry.all.last?.code, 186)
        tests.expectEqual(SystemCountry.all.last?.isoCode, "BM")
        // Table order is strictly increasing.
        var previous = 0
        for country in SystemCountry.all {
            tests.expect(country.code > previous, "table order for \(country.code)")
            previous = country.code
        }
    }

    tests.test("known country codes resolve to the console table") {
        tests.expectEqual(SystemCountry.country(forCode: 49)?.isoCode, "US")
        tests.expectEqual(SystemCountry.country(forCode: 110)?.isoCode, "GB")
        tests.expectEqual(SystemCountry.country(forCode: 160)?.isoCode, "CN")
        tests.expectEqual(SystemCountry.country(forCode: 128)?.isoCode, "TW")
        tests.expectEqual(SystemCountry.country(forCode: 136)?.isoCode, "KR")
        tests.expect(SystemCountry.country(forCode: 2) == nil, "an unused index is not a country")
    }

    tests.test("the automatic country entry shows as Automatic") {
        tests.expectEqual(SystemCountry.automaticCode, 0)
        tests.expectEqual(SystemCountry.displayName(forCode: 0), "Automatic")
        tests.expectEqual(SystemCountry.displayName(forCode: 49), "United States")
    }

    tests.test("the default country matches the runtime default (USA)") {
        tests.expectEqual(SystemCountry.unitedStates.code, 49)
        tests.expectEqual(SystemCountry.unitedStates.isoCode, "US")
        tests.expectEqual(SystemCountry.unitedStates.title, "United States")
    }

    tests.test("country titles are localized and never empty") {
        for country in SystemCountry.all {
            tests.expect(!country.title.isEmpty, "title for \(country.isoCode)")
            tests.expect(!country.englishName.isEmpty, "english name for \(country.isoCode)")
        }
        tests.expectEqual(SystemCountry.country(forCode: 1)?.title, "Japan")
        tests.expectEqual(SystemCountry.country(forCode: 77)?.title, "France")
    }
}

// MARK: - Language

func runLanguageTests() {
    tests.test("the twelve console languages are the runtime ABI values") {
        tests.expectEqual(SystemLanguage.allCases.count, 12)
        tests.expectEqual(SystemLanguage.japanese.rawValue, 0)
        tests.expectEqual(SystemLanguage.english.rawValue, 1)
        tests.expectEqual(SystemLanguage.french.rawValue, 2)
        tests.expectEqual(SystemLanguage.german.rawValue, 3)
        tests.expectEqual(SystemLanguage.italian.rawValue, 4)
        tests.expectEqual(SystemLanguage.spanish.rawValue, 5)
        tests.expectEqual(SystemLanguage.simplifiedChinese.rawValue, 6)
        tests.expectEqual(SystemLanguage.korean.rawValue, 7)
        tests.expectEqual(SystemLanguage.dutch.rawValue, 8)
        tests.expectEqual(SystemLanguage.portuguese.rawValue, 9)
        tests.expectEqual(SystemLanguage.russian.rawValue, 10)
        tests.expectEqual(SystemLanguage.traditionalChinese.rawValue, 11)
    }

    tests.test("language titles pair the app language with the native name") {
        tests.expectEqual(SystemLanguage.english.title, "English")
        tests.expectEqual(SystemLanguage.japanese.title, "Japanese (日本語)")
        tests.expectEqual(SystemLanguage.simplifiedChinese.title, "Simplified Chinese (简体中文)")
        for language in SystemLanguage.allCases {
            tests.expect(!language.nativeName.isEmpty, "native name for \(language.rawValue)")
            tests.expect(!language.localizedName.isEmpty, "localized name for \(language.rawValue)")
        }
    }
}

// MARK: - Clock

func runClockTests() {
    tests.test("the device clock sentinel is negative") {
        tests.expect(SystemClock.deviceClockMillis < 0, "device clock sentinel")
        tests.expectEqual(SystemClock.deviceClockMillis, -1)
    }

    tests.test("the 1900 epoch offset is the console's own") {
        tests.expectEqual(SystemClock.unixEpochOffset, 2_208_988_800)
    }

    tests.test("fixed clock millis round-trip") {
        let date = Date(timeIntervalSince1970: 946_782_001) // 2000-01-01 13:00:01 UTC
        let millis = SystemClock.millisSince1900(from: date)
        let back = SystemClock.date(fromMillisSince1900: millis)
        tests.expectEqual(millis, (946_782_001 + 2_208_988_800) * 1000)
        tests.expect(abs(back.timeIntervalSince1970 - date.timeIntervalSince1970) < 0.002,
                     "date round-trip")
    }

    tests.test("the default simulated time is the reference's 2000-01-01 13:00:01") {
        let components = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month, .day, .hour, .minute, .second],
                            from: SystemClock.defaultSimulatedDate)
        tests.expectEqual(components.year, 2000)
        tests.expectEqual(components.month, 1)
        tests.expectEqual(components.day, 1)
        tests.expectEqual(components.hour, 13)
        tests.expectEqual(components.minute, 0)
        tests.expectEqual(components.second, 1)
    }

    tests.test("clock type choices are device and simulated") {
        tests.expectEqual(SystemClockType.allCases.count, 2)
        tests.expectEqual(SystemClockType.device.rawValue, "device")
        tests.expectEqual(SystemClockType.simulated.rawValue, "simulated")
    }
}

// MARK: - Birthday

func runBirthdayTests() {
    tests.test("birthday validation follows the console ranges") {
        tests.expect(SystemBirthday.isValid(month: 1, day: 1), "1/1")
        tests.expect(SystemBirthday.isValid(month: 12, day: 31), "12/31")
        tests.expect(!SystemBirthday.isValid(month: 0, day: 1), "month 0")
        tests.expect(!SystemBirthday.isValid(month: 13, day: 1), "month 13")
        tests.expect(!SystemBirthday.isValid(month: 1, day: 0), "day 0")
        tests.expect(!SystemBirthday.isValid(month: 1, day: 32), "day 32")
    }

    tests.test("birthday clamping keeps both values in range") {
        let clamped = SystemBirthday.clamped(month: 15, day: 0)
        tests.expectEqual(clamped.month, 12)
        tests.expectEqual(clamped.day, 1)
    }

    tests.test("birthday month titles are localized month names") {
        tests.expectEqual(SystemBirthday.monthTitle(1), "January")
        tests.expectEqual(SystemBirthday.monthTitle(11), "November")
        tests.expectEqual(SystemBirthday.monthTitle(12), "December")
    }
}

// MARK: - Texture sampling

func runTextureSamplingTests() {
    tests.test("texture sampling values are the runtime ABI values") {
        tests.expectEqual(TextureSampling.game.rawValue, 0)
        tests.expectEqual(TextureSampling.nearest.rawValue, 1)
        tests.expectEqual(TextureSampling.linear.rawValue, 2)
        tests.expectEqual(TextureSampling.allCases.count, 3)
        tests.expect(!TextureSampling.game.detail.isEmpty, "game detail")
        tests.expect(!TextureSampling.nearest.detail.isEmpty, "nearest detail")
        tests.expect(!TextureSampling.linear.detail.isEmpty, "linear detail")
    }
}

// MARK: - Render resolution

func runRenderResolutionTests() {
    tests.test("the resolution choices are auto, native and 2x...10x") {
        tests.expectEqual(RenderResolution.allCases.count, 11)
        tests.expectEqual(RenderResolution.auto.multiplier == nil, true)
        tests.expectEqual(RenderResolution.native.multiplier, 1)
        tests.expectEqual(RenderResolution.x2.multiplier, 2)
        tests.expectEqual(RenderResolution.x10.multiplier, 10)
    }

    tests.test("automatic scale fits whole multiples of 400x240 into the screen") {
        // iPhone 10,3 portrait: 1125x2436 pixels.
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 1125, screenHeight: 2436), 2)
        // The same device in landscape.
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 2436, screenHeight: 1125), 4)
        // An iPad Pro 12.9" (2048x2732 points pixels in portrait are 2048x2732).
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 2048, screenHeight: 2732), 5)
        // Tiny screens never go below 1x.
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 400, screenHeight: 240), 1)
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 0, screenHeight: 0), 1)
        // Huge screens clamp at the runtime maximum.
        tests.expectEqual(RenderResolution.autoScale(screenWidth: 8000, screenHeight: 6000), 10)
    }

    tests.test("effective scale honours the explicit choices") {
        tests.expectEqual(RenderResolution.native.effectiveScale(screenWidth: 2436,
                                                                screenHeight: 1125), 1)
        tests.expectEqual(RenderResolution.x3.effectiveScale(screenWidth: 1125,
                                                              screenHeight: 2436), 3)
        tests.expectEqual(RenderResolution.auto.effectiveScale(screenWidth: 2436,
                                                                screenHeight: 1125), 4)
    }

    tests.test("5x and above are marked as very demanding") {
        tests.expect(!RenderResolution.x4.isVeryDemanding, "4x")
        tests.expect(RenderResolution.x5.isVeryDemanding, "5x")
        tests.expect(RenderResolution.x10.isVeryDemanding, "10x")
        tests.expect(!RenderResolution.auto.isVeryDemanding, "auto is not flagged by itself")
    }

    tests.test("resolution titles include the pixel size") {
        tests.expectEqual(RenderResolution.native.title, "Native (400×240)")
        tests.expectEqual(RenderResolution.x2.title, "2× (800×480)")
        tests.expectEqual(RenderResolution.auto.title, "Auto (screen size)")
    }
}

// MARK: - Small screen position

func runSmallScreenPositionTests() {
    tests.test("the small screen has the eight reference places") {
        tests.expectEqual(SmallScreenPosition.allCases.count, 8)
        tests.expectEqual(SmallScreenPosition.shippedDefault, .bottomRight)
        tests.expectEqual(SmallScreenPosition.topRight.rawValue, "topRight")
        tests.expectEqual(SmallScreenPosition.bottom.rawValue, "bottom")
        for position in SmallScreenPosition.allCases {
            tests.expect(!position.title.isEmpty, "title for \(position.rawValue)")
            tests.expect(!position.detail.isEmpty, "detail for \(position.rawValue)")
        }
    }
}

// MARK: - Camera

func runCameraTests() {
    tests.test("the camera source is blank, a picture or the camera") {
        tests.expectEqual(CameraSource.allCases.count, 3)
        tests.expectEqual(CameraSource.none.rawValue, "none")
        tests.expectEqual(CameraSource.picture.rawValue, "picture")
        tests.expectEqual(CameraSource.device.rawValue, "device")
        tests.expectEqual(CameraSource.none.title, "Blank")
        tests.expectEqual(CameraSource.picture.title, "Picture")
        tests.expectEqual(CameraSource.device.title, "Camera")
    }

    tests.test("the three cameras are the per-camera ABI slots") {
        tests.expectEqual(CameraSlot.allCases.count, 3)
        tests.expectEqual(CameraSlot.inner.rawValue, 0)
        tests.expectEqual(CameraSlot.outerLeft.rawValue, 1)
        tests.expectEqual(CameraSlot.outerRight.rawValue, 2)
        tests.expectEqual(CameraSlot.inner.pictureFileName, "inner.png")
        tests.expectEqual(CameraSlot.outerLeft.pictureFileName, "outer_left.png")
        tests.expectEqual(CameraSlot.outerRight.pictureFileName, "outer_right.png")
        for slot in CameraSlot.allCases {
            tests.expect(!slot.title.isEmpty, "title for \(slot.rawValue)")
        }
    }

    tests.test("each camera has its own source and flip") {
        var settings = CameraSettings.shippedDefault
        // 0.5.1 third UI round: every source starts blank; device preferences
        // are inner = front, outer = back and only apply once a source is live.
        tests.expectEqual(settings[.inner].source, .none)
        tests.expectEqual(settings[.inner].device, .front)
        tests.expectEqual(settings[.outerLeft].source, .none)
        tests.expectEqual(settings[.outerLeft].device, .backWide)
        tests.expectEqual(settings[.outerRight].source, .none)
        tests.expectEqual(settings[.outerRight].device, .backWide)
        tests.expectEqual(settings[.outerRight].flip, .none)
        settings[.inner] = CameraSlotSettings(source: .picture, flip: .horizontal)
        settings[.outerRight] = CameraSlotSettings(source: .picture, flip: .both)
        tests.expectEqual(settings[.inner].source, .picture)
        tests.expectEqual(settings[.inner].flip, .horizontal)
        // outerLeft stays at its blank default.
        tests.expectEqual(settings[.outerLeft].source, .none)
        tests.expectEqual(settings[.outerLeft].device, .backWide)
        tests.expectEqual(settings[.outerLeft].flip, .none)
        tests.expectEqual(settings[.outerRight].flip, .both)
        let encoded = try? JSONEncoder().encode(settings)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(CameraSettings.self, from: $0) }
        tests.expectEqual(decoded, settings)
    }

    tests.test("the camera picture can be flipped four ways") {
        tests.expectEqual(CameraFlip.allCases.count, 4)
        tests.expectEqual(CameraFlip.none.rawValue, "none")
        tests.expectEqual(CameraFlip.horizontal.rawValue, "horizontal")
        tests.expectEqual(CameraFlip.vertical.rawValue, "vertical")
        tests.expectEqual(CameraFlip.both.rawValue, "both")
        tests.expect(!CameraFlip.none.flipsHorizontally, "none horizontal")
        tests.expect(!CameraFlip.none.flipsVertically, "none vertical")
        tests.expect(CameraFlip.horizontal.flipsHorizontally, "horizontal horizontal")
        tests.expect(!CameraFlip.horizontal.flipsVertically, "horizontal vertical")
        tests.expect(!CameraFlip.vertical.flipsHorizontally, "vertical horizontal")
        tests.expect(CameraFlip.vertical.flipsVertically, "vertical vertical")
        tests.expect(CameraFlip.both.flipsHorizontally, "both horizontal")
        tests.expect(CameraFlip.both.flipsVertically, "both vertical")
        for flip in CameraFlip.allCases {
            tests.expect(!flip.title.isEmpty, "title for (flip.rawValue)")
        }
    }
}

// MARK: - Snapshot

func runSnapshotTests() {
    tests.test("the shipped runtime snapshot matches the runtime defaults") {
        let snapshot = SystemSettingsSnapshot.shippedDefault
        tests.expectEqual(snapshot.region, .auto)
        tests.expectEqual(snapshot.countryCode, 49)
        tests.expectEqual(snapshot.language, .english)
        tests.expectEqual(snapshot.clockMillis, SystemClock.deviceClockMillis)
        tests.expectEqual(snapshot.birthdayMonth, 1)
        tests.expectEqual(snapshot.birthdayDay, 1)
        tests.expectEqual(snapshot.textureSampling, .game)
        tests.expectEqual(snapshot.disableRightEye, false)
        tests.expectEqual(snapshot.new3DS, false)
    }
}

// MARK: - Camera device choice (0.5.0 final)

func runCameraDeviceTests() {
    tests.test("the default camera device follows the console") {
        tests.expectEqual(CameraDevicePreference.defaultDevice.resolved(for: .inner), .front)
        tests.expectEqual(CameraDevicePreference.defaultDevice.resolved(for: .outerLeft), .backWide)
        tests.expectEqual(CameraDevicePreference.defaultDevice.resolved(for: .outerRight), .backWide)
        tests.expectEqual(CameraDevicePreference.front.resolved(for: .outerLeft), .front)
        tests.expectEqual(CameraDevicePreference.front.resolved(for: .outerRight), .front)
        tests.expectEqual(CameraDevicePreference.backWide.resolved(for: .outerRight), .backWide)
        tests.expectEqual(CameraDevicePreference.backUltraWide.resolved(for: .inner), .backUltraWide)
        tests.expectEqual(CameraDevicePreference.backTelephoto.resolved(for: .inner), .backTelephoto)
        for preference in CameraDevicePreference.allCases {
            tests.expect(!preference.title.isEmpty, "title for (preference.rawValue)")
        }
    }

    tests.test("a camera slot keeps its own device preference in JSON") {
        var settings = CameraSettings.shippedDefault
        settings[.inner] = CameraSlotSettings(source: .device,
                                              flip: .horizontal,
                                              device: .front)
        settings[.outerLeft] = CameraSlotSettings(source: .device,
                                                  flip: .none,
                                                  device: .backUltraWide)
        settings[.outerRight] = CameraSlotSettings(source: .device,
                                                   flip: .vertical,
                                                   device: .backTelephoto)
        tests.expectEqual(settings[.inner].device, .front)
        tests.expectEqual(settings[.outerLeft].device, .backUltraWide)
        tests.expectEqual(settings[.outerRight].device, .backTelephoto)
        let encoded = try? JSONEncoder().encode(settings)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(CameraSettings.self, from: $0) }
        tests.expectEqual(decoded, settings)
        // Older JSON without "device" decodes as the default preference.
        let legacy = Data("""
        {"inner":{"source":"picture","flip":"none"},"outerLeft":{"source":"none","flip":"none"},"outerRight":{"source":"none","flip":"none"}}
        """.utf8)
        let legacySettings = try? JSONDecoder().decode(CameraSettings.self, from: legacy)
        tests.expectEqual(legacySettings?[.inner].source ?? .none, .picture)
        tests.expectEqual(legacySettings?[.inner].device ?? .defaultDevice, .defaultDevice)
    }
}

// MARK: - RGBA frame flips (0.5.0 final live camera shares this)

func runCameraFrameMathTests() {
    let red: [UInt8] = [255, 0, 0, 255]
    let green: [UInt8] = [0, 255, 0, 255]
    let blue: [UInt8] = [0, 0, 255, 255]
    let white: [UInt8] = [255, 255, 255, 255]
    let source = Data(red + green + blue + white) // 2x2: R G / B W

    tests.test("no flip leaves the RGBA buffer untouched") {
        let result = CameraFrameMath.applying(.none, to: source, width: 2, height: 2) ?? Data()
        tests.expectEqual(result, source)
    }

    tests.test("horizontal flip mirrors each row") {
        let result = CameraFrameMath.applying(.horizontal, to: source, width: 2, height: 2) ?? Data()
        tests.expectEqual(result, Data(green + red + white + blue))
    }

    tests.test("vertical flip swaps rows") {
        let result = CameraFrameMath.applying(.vertical, to: source, width: 2, height: 2) ?? Data()
        tests.expectEqual(result, Data(blue + white + red + green))
    }

    tests.test("both flips turn the picture upside down") {
        let result = CameraFrameMath.applying(.both, to: source, width: 2, height: 2) ?? Data()
        tests.expectEqual(result, Data(white + blue + green + red))
    }

    tests.test("a mismatched buffer is refused, not misread") {
        tests.expect(CameraFrameMath.applying(.none, to: source, width: 3, height: 3) == nil,
                     "size mismatch")
    }

    tests.test("BGRA pixels become opaque RGBA") {
        let bgra: [UInt8] = [10, 20, 30, 0, 40, 50, 60, 0]
        var rgba = [UInt8](repeating: 0, count: 8)
        bgra.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            CameraFrameMath.copyBGRAToRGBA(source: base,
                                           sourceOffset: 0,
                                           sourcePixelStep: 4,
                                           destination: &rgba,
                                           destinationOffset: 0,
                                           width: 2)
        }
        tests.expectEqual(rgba, [30, 20, 10, 255, 60, 50, 40, 255])
    }
}

// MARK: - Camera orientation mapping (0.5.1 beta3)

func runCameraOrientationMappingTests() {
    tests.test("portrait maps to portrait video orientation") {
        let back = CameraOrientationMath.mapping(interface: .portrait, isFrontCamera: false)
        tests.expectEqual(back.videoOrientation, .portrait)
        tests.expect(!back.mirrorsHorizontally, "back camera is not mirrored")
        let front = CameraOrientationMath.mapping(interface: .portrait, isFrontCamera: true)
        tests.expectEqual(front.videoOrientation, .portrait)
        tests.expect(front.mirrorsHorizontally, "front camera is mirrored")
    }

    tests.test("upside-down portrait maps to upside-down video") {
        tests.expectEqual(
            CameraOrientationMath.mapping(interface: .portraitUpsideDown, isFrontCamera: false).videoOrientation,
            .portraitUpsideDown
        )
    }

    tests.test("landscape interface orientations cross to the camera's video orientation") {
        // The camera's landscapeLeft/Right are described from the camera's
        // point of view, so the interface's left/right are crossed.
        tests.expectEqual(
            CameraOrientationMath.mapping(interface: .landscapeLeft, isFrontCamera: false).videoOrientation,
            .landscapeRight
        )
        tests.expectEqual(
            CameraOrientationMath.mapping(interface: .landscapeRight, isFrontCamera: false).videoOrientation,
            .landscapeLeft
        )
    }

    tests.test("the front camera keeps the same rotation and is mirrored in every orientation") {
        for interface in CameraInterfaceOrientation.allCases {
            let front = CameraOrientationMath.mapping(interface: interface, isFrontCamera: true)
            let back = CameraOrientationMath.mapping(interface: interface, isFrontCamera: false)
            tests.expectEqual(front.videoOrientation, back.videoOrientation)
            tests.expect(front.mirrorsHorizontally, "front mirrored for \(interface.rawValue)")
            tests.expect(!back.mirrorsHorizontally, "back not mirrored for \(interface.rawValue)")
        }
    }

    tests.test("all interface orientations are mapped") {
        tests.expectEqual(CameraInterfaceOrientation.allCases.count, 4)
        tests.expectEqual(Set(CameraInterfaceOrientation.allCases.map {
            CameraOrientationMath.mapping(interface: $0, isFrontCamera: false).videoOrientation
        }).count, 4)
    }
}

// MARK: - Camera shipped default (0.5.1)

func runCameraDefaultTests() {
    tests.test("the shipped camera default is blank with front/back device preferences") {
        let defaults = CameraSettings.shippedDefault
        tests.expectEqual(defaults[.inner], CameraSlotSettings(source: .none, device: .front))
        tests.expectEqual(defaults[.outerLeft], CameraSlotSettings(source: .none, device: .backWide))
        tests.expectEqual(defaults[.outerRight], CameraSlotSettings(source: .none, device: .backWide))
        tests.expectEqual(CameraSettings.legacyShippedDefault, CameraSettings())
        tests.expectEqual(CameraSettings.legacyLiveFrontShippedDefault,
                          CameraSettings(inner: CameraSlotSettings(source: .device, device: .front),
                                         outerLeft: CameraSlotSettings(source: .device, device: .front),
                                         outerRight: CameraSlotSettings(source: .device, device: .front)))
        tests.expectEqual(CameraSettings.legacyOuterLiveShippedDefault,
                          CameraSettings(outerLeft: CameraSlotSettings(source: .device, device: .front),
                                         outerRight: CameraSlotSettings(source: .device, device: .front)))
        tests.expectEqual(CameraSettings.migratingLegacyConfiguration(CameraSettings.legacyShippedDefault),
                          CameraSettings.shippedDefault)
        tests.expectEqual(CameraSettings.migratingLegacyConfiguration(
                              CameraSettings.legacyLiveFrontShippedDefault),
                          CameraSettings.shippedDefault)
        tests.expectEqual(CameraSettings.migratingLegacyConfiguration(
                              CameraSettings.legacyOuterLiveShippedDefault),
                          CameraSettings.shippedDefault)
        // An explicit user configuration is left exactly as stored (no live
        // camera is silently turned on or off for it).
        var explicit = CameraSettings()
        explicit[.inner] = CameraSlotSettings(source: .picture, flip: .horizontal)
        explicit[.outerLeft] = CameraSlotSettings(source: .device, device: .backWide)
        let kept = CameraSettings.migratingLegacyConfiguration(explicit)
        tests.expectEqual(kept, explicit)
        var pictureOuter = CameraSettings()
        pictureOuter[.outerRight] = CameraSlotSettings(source: .picture, flip: .both)
        tests.expectEqual(CameraSettings.migratingLegacyConfiguration(pictureOuter), pictureOuter)
    }
}

// MARK: - Amiibo store (0.5.0 final)

func runAmiiboStoreTests() {
    tests.test("a 540-byte .bin dump becomes the current amiibo") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-model-amiibo-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("tag.bin")
        let dump = Data(repeating: 0x5A, count: AmiiboStore.expectedDumpBytes)
        try? dump.write(to: source)
        let result = AmiiboStore.importFile(from: source, documents: documents)
        guard case .success(let file) = result else {
            tests.fail("expected a successful import")
            return
        }
        tests.expectEqual(file.bytes, 540)
        tests.expectEqual(file.name, "tag.bin")
        tests.expectEqual(AmiiboStore.currentFile(documents: documents)?.name ?? "", "tag.bin")
        // 0.5.1: the folder lists several dumps; importing another keeps both.
        let second = root.appendingPathComponent("other.bin")
        try? Data(repeating: 0x33, count: 540).write(to: second)
        _ = AmiiboStore.importFile(from: second, documents: documents)
        tests.expectEqual(AmiiboStore.availableFiles(documents: documents).count, 2)
        tests.expectEqual(AmiiboStore.currentFile(documents: documents)?.name ?? "", "other.bin")
        tests.expectEqual(AmiiboStore.file(named: "tag.bin", documents: documents)?.bytes ?? 0, 540)
        tests.expectNil(AmiiboStore.removeFile(named: "other.bin", documents: documents))
        tests.expectEqual(AmiiboStore.availableFiles(documents: documents).map { $0.name }, ["tag.bin"])
        tests.expectNil(AmiiboStore.removeFile(named: "tag.bin", documents: documents))
        tests.expectEqual(AmiiboStore.availableFiles(documents: documents).count, 0)
    }

    tests.test("the list shows every .bin and contains() only accepts documents dumps") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-model-amiibolist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let folder = AmiiboStore.folderURL(documents: documents)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["b.bin", "a.bin", "notes.txt"] {
            try? Data(repeating: 0x5A, count: 540).write(to: folder.appendingPathComponent(name))
        }
        tests.expectEqual(AmiiboStore.availableFiles(documents: documents).map { $0.name },
                          ["a.bin", "b.bin"])
        let inside = folder.appendingPathComponent("a.bin")
        tests.expect(AmiiboStore.contains(url: inside, documents: documents), "inside dump")
        tests.expect(!AmiiboStore.contains(url: root.appendingPathComponent("outside.bin"),
                                           documents: documents), "outside file")
    }

    tests.test("a file that is not a 540-byte dump is refused") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-model-badamiibo-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("short.bin")
        try? Data(repeating: 0, count: 12).write(to: source)
        let result = AmiiboStore.importFile(from: source, documents: documents)
        if case .success = result {
            tests.fail("a 12-byte file must be refused")
        }
        tests.expectNil(AmiiboStore.currentFile(documents: documents))
    }

    tests.test("amiibo file names are sanitized and stay .bin") {
        tests.expectEqual(AmiiboStore.sanitizedName("../../Tag One.bin"), "TagOne.bin")
        tests.expectEqual(AmiiboStore.sanitizedName("ünïcode tag"), "ncodetag.bin")
        tests.expectEqual(AmiiboStore.sanitizedName(""), "amiibo.bin")
    }
}

// MARK: - Console profile (0.5.0 final)

func runSystemProfileTests() {
    tests.test("the user name is cut to the console's 10 UTF-16 units") {
        tests.expectEqual(SystemProfile.sanitizedUsername("Player"), "Player")
        tests.expectEqual(SystemProfile.sanitizedUsername(String(repeating: "A", count: 12)),
                          String(repeating: "A", count: 10))
        // an emoji is two UTF-16 units, so five emoji fit and the sixth is cut
        tests.expectEqual(SystemProfile.sanitizedUsername("😀😀😀😀😀😀"), "😀😀😀😀😀")
        tests.expectEqual(SystemProfile.sanitizedUsername("a\nb\tc"), "abc")
        tests.expectEqual(SystemProfile.sanitizedUsername(""), "")
    }

    tests.test("MAC addresses are parsed to the canonical colon form") {
        tests.expectEqual(SystemProfile.normalizedMAC("40:F4:07:00:00:01"), "40:F4:07:00:00:01")
        tests.expectEqual(SystemProfile.normalizedMAC("40-f4-07-00-00-01"), "40:F4:07:00:00:01")
        tests.expectEqual(SystemProfile.normalizedMAC("40F407000001"), "40:F4:07:00:00:01")
        tests.expectEqual(SystemProfile.normalizedMAC(" 40 f4 07 00 00 01 "), "40:F4:07:00:00:01")
        tests.expectNil(SystemProfile.normalizedMAC("40:F4:07:00:00"))
        tests.expectNil(SystemProfile.normalizedMAC("40:F4:07:00:00:01:99"))
        tests.expectNil(SystemProfile.normalizedMAC("GG:F4:07:00:00:01"))
        tests.expectNil(SystemProfile.normalizedMAC(""))
    }

    tests.test("coins and steps are clamped to the console ranges") {
        tests.expectEqual(SystemProfile.clampedPlayCoins(-1), 0)
        tests.expectEqual(SystemProfile.clampedPlayCoins(301), 300)
        tests.expectEqual(SystemProfile.clampedPlayCoins(123), 123)
        tests.expectEqual(SystemProfile.clampedStepsPerHour(-5), 0)
        tests.expectEqual(SystemProfile.clampedStepsPerHour(70_000), 65_535)
        tests.expectEqual(SystemProfile.clampedStepsPerHour(5_000), 5_000)
        tests.expectEqual(SystemProfile.playCoinsRange, 0...300)
        tests.expectEqual(SystemProfile.stepsPerHourRange, 0...65535)
    }

    tests.test("the console ID is shown as a fixed 0x hex value") {
        tests.expectEqual(SystemProfile.formattedConsoleID(0x5A4B_0000_0000_0001),
                          "0x5A4B000000000001")
        tests.expectEqual(SystemProfile.formattedConsoleID(0), "0x0000000000000000")
    }

    tests.test("the default profile matches the runtime defaults") {
        let snapshot = SystemSettingsSnapshot.shippedDefault
        tests.expectEqual(snapshot.username, "Zakuro")
        tests.expectEqual(snapshot.macAddress, "40:F4:07:00:00:01")
        tests.expectEqual(snapshot.playCoins, 42)
        tests.expectEqual(snapshot.stepsPerHour, 0)
    }
}

// MARK: - Shared font (0.5.0 final)

func runSharedFontTests() {
    tests.test("the shared font env and resource names are stable") {
        tests.expectEqual(SharedFontSupport.environmentKey, "ZAKURO_SHARED_FONT")
        tests.expectEqual(SharedFontSupport.cjkEnvironmentKey, "ZAKURO_SHARED_FONT_CJK")
        tests.expectEqual(SharedFontSupport.languageEnvironmentKey, "ZAKURO_SHARED_FONT_LANG")
        tests.expectEqual(SharedFontSupport.resourceName, "NotoSansJP-Regular-subset")
        tests.expectEqual(SharedFontSupport.simplifiedChineseResourceName,
                          "NotoSansSC-Regular-subset")
        tests.expectEqual(SharedFontSupport.resourceExtension, "otf")
    }

    tests.test("the Japanese language maps to the JP path and jp lang") {
        let configuration = SharedFontSupport.configuration(
            language: .japanese,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf"
        )
        tests.expectEqual(configuration.effective, .japanese)
        tests.expectEqual(configuration.commands, [
            .set(key: SharedFontSupport.environmentKey, value: "/app/jp.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.japanese.rawValue),
            .unset(key: SharedFontSupport.cjkEnvironmentKey),
        ])
        tests.expect(configuration.warnings.isEmpty, "no warnings for jp")
    }

    tests.test("the Simplified Chinese language sets the CJK path and sc lang") {
        let configuration = SharedFontSupport.configuration(
            language: .simplifiedChinese,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf"
        )
        tests.expectEqual(configuration.effective, .simplifiedChinese)
        tests.expectEqual(configuration.commands, [
            .set(key: SharedFontSupport.cjkEnvironmentKey, value: "/app/sc.otf"),
            .set(key: SharedFontSupport.environmentKey, value: "/app/jp.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.simplifiedChinese.rawValue),
        ])
        tests.expect(configuration.warnings.isEmpty, "no warnings for sc")
    }

    tests.test("a missing SC font falls back to Japanese with a warning") {
        let configuration = SharedFontSupport.configuration(
            language: .simplifiedChinese,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: nil
        )
        tests.expectEqual(configuration.requested, .simplifiedChinese)
        tests.expectEqual(configuration.effective, .japanese)
        tests.expectEqual(configuration.commands, [
            .set(key: SharedFontSupport.environmentKey, value: "/app/jp.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.japanese.rawValue),
            .unset(key: SharedFontSupport.cjkEnvironmentKey),
        ])
        tests.expectEqual(configuration.warnings.count, 1)
        tests.expect(configuration.warnings.first?.contains("falling back") == true,
                     configuration.warnings.joined(separator: "; "))
    }

    tests.test("a missing JP font warns but keeps the SC font usable") {
        let configuration = SharedFontSupport.configuration(
            language: .simplifiedChinese,
            japanesePath: nil,
            simplifiedChinesePath: "/app/sc.otf"
        )
        tests.expectEqual(configuration.effective, .simplifiedChinese)
        tests.expectEqual(configuration.commands, [
            .set(key: SharedFontSupport.cjkEnvironmentKey, value: "/app/sc.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.simplifiedChinese.rawValue),
        ])
        tests.expectEqual(configuration.warnings.count, 1)
    }

    tests.test("diagnostics report the language and both font paths") {
        let missing = SharedFontSupport.diagnosticsLine(
            language: .japanese,
            japanesePath: nil,
            simplifiedChinesePath: nil,
            environment: [:]
        )
        tests.expect(missing.contains("shared_font_lang=jp"), missing)
        tests.expect(missing.contains("effective=jp"), missing)
        tests.expect(missing.contains("jp=missing"), missing)
        tests.expect(missing.contains("sc=missing"), missing)

        let applied = SharedFontSupport.diagnosticsLine(
            language: .simplifiedChinese,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf",
            environment: [
                SharedFontSupport.environmentKey: "/app/jp.otf",
                SharedFontSupport.cjkEnvironmentKey: "/app/sc.otf",
                SharedFontSupport.languageEnvironmentKey: "sc",
            ]
        )
        tests.expect(applied.contains("shared_font_lang=sc"), applied)
        tests.expect(applied.contains("effective=sc"), applied)
        tests.expect(applied.contains("jp=applied:/app/jp.otf"), applied)
        tests.expect(applied.contains("sc=applied:/app/sc.otf"), applied)

        let notApplied = SharedFontSupport.diagnosticsLine(
            language: .japanese,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf",
            environment: [:]
        )
        tests.expect(notApplied.contains("not applied:/app/jp.otf"), notApplied)
    }

    tests.test("the shared font language cases and defaults are stable") {
        tests.expectEqual(SharedFontLanguage.allCases,
                          [.automatic, .japanese, .simplifiedChinese])
        tests.expectEqual(SharedFontLanguage.automatic.rawValue, "auto")
        tests.expectEqual(SharedFontLanguage.japanese.rawValue, "jp")
        tests.expectEqual(SharedFontLanguage.simplifiedChinese.rawValue, "sc")
        for language in SharedFontLanguage.allCases {
            tests.expect(!language.title.isEmpty, "title for \(language.rawValue)")
            tests.expect(!language.detail.isEmpty, "detail for \(language.rawValue)")
        }
    }

    tests.test("automatic follows the first system language") {
        tests.expectEqual(SharedFontLanguage.automatic.resolved(systemLanguageIdentifiers: ["zh-Hans-CN"]),
                          .simplifiedChinese)
        tests.expectEqual(SharedFontLanguage.automatic.resolved(systemLanguageIdentifiers: ["zh-Hant-TW"]),
                          .simplifiedChinese)
        tests.expectEqual(SharedFontLanguage.automatic.resolved(systemLanguageIdentifiers: ["ja-JP"]),
                          .japanese)
        tests.expectEqual(SharedFontLanguage.automatic.resolved(systemLanguageIdentifiers: ["en-US"]),
                          .japanese)
        tests.expectEqual(SharedFontLanguage.automatic.resolved(systemLanguageIdentifiers: []),
                          .japanese)
        tests.expectEqual(SharedFontLanguage.japanese.resolved(systemLanguageIdentifiers: ["zh-Hans"]),
                          .japanese)
        tests.expectEqual(SharedFontLanguage.simplifiedChinese.resolved(systemLanguageIdentifiers: ["ja-JP"]),
                          .simplifiedChinese)
    }

    tests.test("an automatic configuration resolves to the system language") {
        let chinese = SharedFontSupport.configuration(
            language: .automatic,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf",
            systemLanguageIdentifiers: ["zh-Hans"]
        )
        tests.expectEqual(chinese.requested, .simplifiedChinese)
        tests.expectEqual(chinese.effective, .simplifiedChinese)
        tests.expectEqual(chinese.commands, [
            .set(key: SharedFontSupport.cjkEnvironmentKey, value: "/app/sc.otf"),
            .set(key: SharedFontSupport.environmentKey, value: "/app/jp.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.simplifiedChinese.rawValue),
        ])
        let japanese = SharedFontSupport.configuration(
            language: .automatic,
            japanesePath: "/app/jp.otf",
            simplifiedChinesePath: "/app/sc.otf",
            systemLanguageIdentifiers: ["en-US"]
        )
        tests.expectEqual(japanese.effective, .japanese)
        tests.expectEqual(japanese.commands, [
            .set(key: SharedFontSupport.environmentKey, value: "/app/jp.otf"),
            .set(key: SharedFontSupport.languageEnvironmentKey,
                 value: SharedFontLanguage.japanese.rawValue),
            .unset(key: SharedFontSupport.cjkEnvironmentKey),
        ])
    }

    tests.test("the console font block env is off by default and applies when enabled") {
        let off = SharedFontSupport.consoleFontBlockPlan(enabled: false, path: "/app/shared_font.bin")
        tests.expectEqual(off.commands, [.unset(key: SharedFontSupport.blockEnvironmentKey)])
        tests.expect(off.warnings.isEmpty, "off has no warning")

        let on = SharedFontSupport.consoleFontBlockPlan(enabled: true, path: "/app/shared_font.bin")
        tests.expectEqual(on.commands, [
            .set(key: SharedFontSupport.blockEnvironmentKey, value: "/app/shared_font.bin"),
        ])
        tests.expect(on.warnings.isEmpty, "an existing file has no warning")
    }

    tests.test("an enabled console font block without a file warns and falls back") {
        let missing = SharedFontSupport.consoleFontBlockPlan(enabled: true, path: nil)
        tests.expectEqual(missing.commands, [.unset(key: SharedFontSupport.blockEnvironmentKey)])
        tests.expectEqual(missing.warnings.count, 1)
        tests.expect(missing.warnings.first?.contains("bundled shared font") == true,
                     missing.warnings.joined(separator: "; "))
    }

    tests.test("a build without the font resources keeps the fallback and does not crash") {
        // The host test executable has no Resources: the lookups are nil, the
        // configuration warns and no setenv call is attempted for the fonts.
        tests.expectNil(SharedFontSupport.bundledFontPath(bundle: .main))
        tests.expectNil(SharedFontSupport.bundledFontPath(for: .simplifiedChinese, bundle: .main))
        let configuration = SharedFontSupport.configure(language: .japanese, bundle: .main)
        tests.expectNil(configuration.japanesePath)
        tests.expectEqual(configuration.warnings.count, 1)
    }
}

// MARK: - Console font file (0.5.0 final)

/// Builds a synthetic CFNU shared font block: header + magic + zero payload.
private func makeConsoleFontBlock(status: UInt32 = 2,
                                  version: UInt32 = 1,
                                  blockSize: UInt32 = 0x1000,
                                  magic: String = "CFNU",
                                  fileSize: Int = 0x2000) -> Data {
    func write(_ value: UInt32, at offset: Int, in data: inout Data) {
        for index in 0..<4 {
            data[offset + index] = UInt8((value >> (8 * index)) & 0xFF)
        }
    }
    var data = Data(repeating: 0, count: max(fileSize, ConsoleFontFileStore.headerSize + 4))
    write(status, at: 0, in: &data)
    write(version, at: 4, in: &data)
    write(blockSize, at: 8, in: &data)
    let magicBytes = Array(magic.utf8.prefix(4))
    for (index, byte) in magicBytes.enumerated() {
        data[ConsoleFontFileStore.headerSize + index] = byte
    }
    return data
}

func runConsoleFontFileTests() {
    tests.test("a valid CFNU block passes validation") {
        let data = makeConsoleFontBlock()
        let result = ConsoleFontFileStore.validate(header: data,
                                                   fileSize: data.count,
                                                   url: URL(fileURLWithPath: "/tmp/shared_font.bin"))
        guard case .success(let file) = result else {
            tests.fail("expected a valid block")
            return
        }
        tests.expectEqual(file.blockSize, 0x1000)
        tests.expectEqual(file.bytes, data.count)
    }

    tests.test("bad console font headers are rejected") {
        let cases: [(String, Data, Int)] = [
            ("status", makeConsoleFontBlock(status: 1), 0x2000),
            ("version", makeConsoleFontBlock(version: 2), 0x2000),
            ("size zero", makeConsoleFontBlock(blockSize: 0), 0x2000),
            ("size too large", makeConsoleFontBlock(blockSize: 0x500000), 0x600000),
            ("magic", makeConsoleFontBlock(magic: "XXXX"), 0x2000),
            ("too short", makeConsoleFontBlock(), 0x40),
            ("size does not fit", makeConsoleFontBlock(blockSize: 0x1FF0), 0x2000),
        ]
        for (label, data, fileSize) in cases {
            let result = ConsoleFontFileStore.validate(header: data,
                                                       fileSize: fileSize,
                                                       url: URL(fileURLWithPath: "/tmp/shared_font.bin"))
            if case .success = result {
                tests.fail("expected " + label + " to be refused")
            }
        }
    }

    tests.test("import copies the block and remove deletes it") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-model-consolefont-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("shared_font.bin")
        let data = makeConsoleFontBlock()
        try? data.write(to: source)

        switch ConsoleFontFileStore.importFile(from: source, documents: documents) {
        case .failure(let error):
            tests.fail("import failed: " + error.message)
        case .success:
            break
        }
        tests.expect(ConsoleFontFileStore.status(documents: documents).isValid,
                     "imported block should be valid")
        tests.expectEqual(ConsoleFontFileStore.diagnosticsLine(enabled: false, documents: documents), "off")
        tests.expect(ConsoleFontFileStore.diagnosticsLine(enabled: true, documents: documents)
            .hasPrefix("applied:"), "enabled diagnostics")
        tests.expectNil(ConsoleFontFileStore.remove(documents: documents))
        tests.expectEqual(ConsoleFontFileStore.status(documents: documents), .missing)
        tests.expectEqual(ConsoleFontFileStore.diagnosticsLine(enabled: true, documents: documents), "missing")
    }

    tests.test("an invalid console font file is refused on import") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-model-badconsolefont-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("shared_font.bin")
        try? Data(repeating: 0, count: 0x2000).write(to: source)
        switch ConsoleFontFileStore.importFile(from: source, documents: documents) {
        case .success:
            tests.fail("an all-zero file must be refused")
        case .failure:
            break
        }
        tests.expectEqual(ConsoleFontFileStore.status(documents: documents), .missing)
    }
}

// MARK: - Custom texture packs (0.5.1)

func runTexturePackStatusTests() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("settings-model-texturepacks-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let documents = root.appendingPathComponent("Documents", isDirectory: true)
    try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)

    tests.test("installed packs are listed and disabling renames the folder") {
        let titleID = "0004000000055E00"
        let folder = TexturePackStatus.folderURL(documents: documents, titleID: titleID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: folder.appendingPathComponent("pack.json"))
        try? Data("png".utf8).write(to: folder.appendingPathComponent("a.png"))
        try? Data("png".utf8).write(to: folder.appendingPathComponent("b.png"))

        let installed = TexturePackStatus.installed(documents: documents)
        tests.expectEqual(installed.count, 1)
        guard let pack = installed.first else { return }
        tests.expectEqual(pack.titleID, titleID)
        tests.expect(pack.isInstalled, "pack is installed")
        tests.expect(pack.isEnabled, "pack is enabled")
        tests.expectEqual(pack.pictureCount, 2)
        tests.expect(pack.hasManifest, "manifest")

        tests.expectNil(pack.setEnabled(false, documents: documents))
        let disabled = TexturePackStatus.installed(documents: documents)
        tests.expectEqual(disabled.count, 1)
        tests.expectEqual(disabled.first?.isEnabled, false)
        tests.expect(FileManager.default.fileExists(
            atPath: TexturePackStatus.disabledFolderURL(documents: documents, titleID: titleID).path
        ), "disabled folder exists")

        tests.expectNil(disabled[0].setEnabled(true, documents: documents))
        tests.expectEqual(TexturePackStatus.installed(documents: documents).first?.isEnabled, true)
    }

    tests.test("an empty data folder has no packs") {
        let empty = root.appendingPathComponent("EmptyDocuments", isDirectory: true)
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        tests.expectEqual(TexturePackStatus.installed(documents: empty).count, 0)
    }

    tests.test("only 16-digit hex title folders are considered") {
        let hexDocuments = root.appendingPathComponent("HexDocuments", isDirectory: true)
        let data = hexDocuments.appendingPathComponent("data", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let bogus = data.appendingPathComponent("not-a-title", isDirectory: true)
        try? FileManager.default.createDirectory(at: bogus, withIntermediateDirectories: true)
        tests.expectEqual(TexturePackStatus.installed(documents: hexDocuments).count, 0)
    }
}

