//
//  SystemSettingsModel.swift
//  3ds2apple
//
//  The model behind the 0.5.0-beta1 System and Graphics settings: the emulated
//  console's region, country, language, system clock, birthday, texture
//  sampling, internal render resolution and the small-screen position of the
//  "Large screen" landscape layout.
//
//  Foundation only, on purpose:
//    - AppSettings stores these values and the Settings pages show them;
//    - the host unit tests (ios/app/Tests/SettingsModelTests) compile this file
//      with swiftc on the macOS VM, without UIKit or the runtime library;
//    - the numeric values are exactly the C ABI values task-27 added to
//      ios/ZakuroBridge.h (zk_set_region / zk_set_country / zk_set_language /
//      zk_set_clock / zk_set_birthday / zk_set_texture_sampling).
//
//  The country table is the console's own country-code table (the facts 3dbrew
//  documents: table index, ISO 3166-1 alpha-2 code and English name). The
//  displayed country name comes from the system locale data for that ISO code,
//  so English and Simplified Chinese both come from iOS itself and no 133-name
//  translation table is maintained here.
//

import Foundation

// MARK: - Region

/// The emulated console's region, the value zk_set_region() takes.
///
/// The automatic choice (0) lets the loader derive the region from the current
/// game's SMDH product code, which is what the runtime does without an
/// override; every other case forces the console region the game sees.
enum SystemRegion: Int, CaseIterable, Identifiable {
    case auto = 0
    case japan = 1
    case usa = 2
    case europe = 3
    case australia = 4
    case china = 5
    case korea = 6
    case taiwan = 7

    var id: Int { rawValue }

    /// The console region codes the reference settings page lists.
    var code: String {
        switch self {
        case .auto: return "AUTO"
        case .japan: return "JPN"
        case .usa: return "USA"
        case .europe: return "EUR"
        case .australia: return "AUS"
        case .china: return "CHN"
        case .korea: return "KOR"
        case .taiwan: return "TWN"
        }
    }

    var title: String {
        switch self {
        case .auto:
            return L10n.tr("Auto (from the game's product code)")
        case .japan:
            return L10n.tr("Japan")
        case .usa:
            return L10n.tr("USA")
        case .europe:
            return L10n.tr("Europe")
        case .australia:
            return L10n.tr("Australia")
        case .china:
            return L10n.tr("China")
        case .korea:
            return L10n.tr("Korea")
        case .taiwan:
            return L10n.tr("Taiwan")
        }
    }

    /// What the row shows: the code, or just Auto for the automatic choice.
    var displayValue: String {
        self == .auto ? L10n.tr("Auto") : code
    }

    var detail: String {
        switch self {
        case .auto:
            return L10n.tr("Uses the region the game's own product code names.")
        default:
            return L10n.tr("The console region the game sees. Applies after the game is reloaded.")
        }
    }
}

// MARK: - Country

/// One country/region of the console's country-code table.
///
/// A struct, not an enum: the console table has 133 entries and the raw value
/// alone (the number zk_set_country() takes) does not say what the entry is.
/// The stored setting is the console code; the title is localized through the
/// system locale data for the ISO code.
struct SystemCountry: Hashable, Identifiable {
    /// The console's country-code table index (the value for zk_set_country()).
    let code: Int
    /// ISO 3166-1 alpha-2 code, used for the localized display name.
    let isoCode: String
    /// The console table's English name, used when the locale has no name.
    let englishName: String

    var id: Int { code }

    /// Name shown in the app's language. The two shipped app languages are
    /// English and Simplified Chinese; the locale data provides both, and the
    /// table's English name is the last fallback.
    var title: String {
        let identifier = L10n.currentLanguage == .simplifiedChinese ? "zh_Hans" : "en_US"
        return Locale(identifier: identifier).localizedString(forRegionCode: isoCode) ?? englishName
    }

    /// The shipped default, matching the runtime's own default (USA).
    static let unitedStates = SystemCountry(code: 49, isoCode: "US", englishName: "United States")

    /// The "Automatic" pseudo entry: zk_set_country(0) means "use the current
    /// region's default country" (the console semantics), not a country row.
    static let automaticCode = 0

    static func country(forCode code: Int) -> SystemCountry? {
        all.first { $0.code == code }
    }

    /// The row/picker label for a stored console country code: the country's
    /// localized name, or Automatic when no explicit country is selected.
    static func displayName(forCode code: Int) -> String {
        country(forCode: code)?.title ?? L10n.tr("Automatic")
    }

    /// Every country/region in the console's country-code table, in table
    /// order. The raw values are the numbers zk_set_country() takes.
    static let all: [SystemCountry] = [
        SystemCountry(code: 1, isoCode: "JP", englishName: "Japan"),
        SystemCountry(code: 8, isoCode: "AI", englishName: "Anguilla"),
        SystemCountry(code: 9, isoCode: "AG", englishName: "Antigua and Barbuda"),
        SystemCountry(code: 10, isoCode: "AR", englishName: "Argentina"),
        SystemCountry(code: 11, isoCode: "AW", englishName: "Aruba"),
        SystemCountry(code: 12, isoCode: "BS", englishName: "Bahamas"),
        SystemCountry(code: 13, isoCode: "BB", englishName: "Barbados"),
        SystemCountry(code: 14, isoCode: "BZ", englishName: "Belize"),
        SystemCountry(code: 15, isoCode: "BO", englishName: "Bolivia"),
        SystemCountry(code: 16, isoCode: "BR", englishName: "Brazil"),
        SystemCountry(code: 17, isoCode: "VG", englishName: "British Virgin Islands"),
        SystemCountry(code: 18, isoCode: "CA", englishName: "Canada"),
        SystemCountry(code: 19, isoCode: "KY", englishName: "Cayman Islands"),
        SystemCountry(code: 20, isoCode: "CL", englishName: "Chile"),
        SystemCountry(code: 21, isoCode: "CO", englishName: "Colombia"),
        SystemCountry(code: 22, isoCode: "CR", englishName: "Costa Rica"),
        SystemCountry(code: 23, isoCode: "DM", englishName: "Dominica"),
        SystemCountry(code: 24, isoCode: "DO", englishName: "Dominican Republic"),
        SystemCountry(code: 25, isoCode: "EC", englishName: "Ecuador"),
        SystemCountry(code: 26, isoCode: "SV", englishName: "El Salvador"),
        SystemCountry(code: 27, isoCode: "GF", englishName: "French Guiana"),
        SystemCountry(code: 28, isoCode: "GD", englishName: "Grenada"),
        SystemCountry(code: 29, isoCode: "GP", englishName: "Guadeloupe"),
        SystemCountry(code: 30, isoCode: "GT", englishName: "Guatemala"),
        SystemCountry(code: 31, isoCode: "GY", englishName: "Guyana"),
        SystemCountry(code: 32, isoCode: "HT", englishName: "Haiti"),
        SystemCountry(code: 33, isoCode: "HN", englishName: "Honduras"),
        SystemCountry(code: 34, isoCode: "JM", englishName: "Jamaica"),
        SystemCountry(code: 35, isoCode: "MQ", englishName: "Martinique"),
        SystemCountry(code: 36, isoCode: "MX", englishName: "Mexico"),
        SystemCountry(code: 37, isoCode: "MS", englishName: "Montserrat"),
        SystemCountry(code: 38, isoCode: "AN", englishName: "Netherlands Antilles"),
        SystemCountry(code: 39, isoCode: "NI", englishName: "Nicaragua"),
        SystemCountry(code: 40, isoCode: "PA", englishName: "Panama"),
        SystemCountry(code: 41, isoCode: "PY", englishName: "Paraguay"),
        SystemCountry(code: 42, isoCode: "PE", englishName: "Peru"),
        SystemCountry(code: 43, isoCode: "KN", englishName: "Saint Kitts and Nevis"),
        SystemCountry(code: 44, isoCode: "LC", englishName: "Saint Lucia"),
        SystemCountry(code: 45, isoCode: "VC", englishName: "Saint Vincent and the Grenadines"),
        SystemCountry(code: 46, isoCode: "SR", englishName: "Suriname"),
        SystemCountry(code: 47, isoCode: "TT", englishName: "Trinidad and Tobago"),
        SystemCountry(code: 48, isoCode: "TC", englishName: "Turks and Caicos Islands"),
        SystemCountry(code: 49, isoCode: "US", englishName: "United States"),
        SystemCountry(code: 50, isoCode: "UY", englishName: "Uruguay"),
        SystemCountry(code: 51, isoCode: "VI", englishName: "US Virgin Islands"),
        SystemCountry(code: 52, isoCode: "VE", englishName: "Venezuela"),
        SystemCountry(code: 64, isoCode: "AL", englishName: "Albania"),
        SystemCountry(code: 65, isoCode: "AU", englishName: "Australia"),
        SystemCountry(code: 66, isoCode: "AT", englishName: "Austria"),
        SystemCountry(code: 67, isoCode: "BE", englishName: "Belgium"),
        SystemCountry(code: 68, isoCode: "BA", englishName: "Bosnia and Herzegovina"),
        SystemCountry(code: 69, isoCode: "BW", englishName: "Botswana"),
        SystemCountry(code: 70, isoCode: "BG", englishName: "Bulgaria"),
        SystemCountry(code: 71, isoCode: "HR", englishName: "Croatia"),
        SystemCountry(code: 72, isoCode: "CY", englishName: "Cyprus"),
        SystemCountry(code: 73, isoCode: "CZ", englishName: "Czech Republic"),
        SystemCountry(code: 74, isoCode: "DK", englishName: "Denmark"),
        SystemCountry(code: 75, isoCode: "EE", englishName: "Estonia"),
        SystemCountry(code: 76, isoCode: "FI", englishName: "Finland"),
        SystemCountry(code: 77, isoCode: "FR", englishName: "France"),
        SystemCountry(code: 78, isoCode: "DE", englishName: "Germany"),
        SystemCountry(code: 79, isoCode: "GR", englishName: "Greece"),
        SystemCountry(code: 80, isoCode: "HU", englishName: "Hungary"),
        SystemCountry(code: 81, isoCode: "IS", englishName: "Iceland"),
        SystemCountry(code: 82, isoCode: "IE", englishName: "Ireland"),
        SystemCountry(code: 83, isoCode: "IT", englishName: "Italy"),
        SystemCountry(code: 84, isoCode: "LV", englishName: "Latvia"),
        SystemCountry(code: 85, isoCode: "LS", englishName: "Lesotho"),
        SystemCountry(code: 86, isoCode: "LI", englishName: "Liechtenstein"),
        SystemCountry(code: 87, isoCode: "LT", englishName: "Lithuania"),
        SystemCountry(code: 88, isoCode: "LU", englishName: "Luxembourg"),
        SystemCountry(code: 89, isoCode: "MK", englishName: "Macedonia"),
        SystemCountry(code: 90, isoCode: "MT", englishName: "Malta"),
        SystemCountry(code: 91, isoCode: "ME", englishName: "Montenegro"),
        SystemCountry(code: 92, isoCode: "MZ", englishName: "Mozambique"),
        SystemCountry(code: 93, isoCode: "NA", englishName: "Namibia"),
        SystemCountry(code: 94, isoCode: "NL", englishName: "Netherlands"),
        SystemCountry(code: 95, isoCode: "NZ", englishName: "New Zealand"),
        SystemCountry(code: 96, isoCode: "NO", englishName: "Norway"),
        SystemCountry(code: 97, isoCode: "PL", englishName: "Poland"),
        SystemCountry(code: 98, isoCode: "PT", englishName: "Portugal"),
        SystemCountry(code: 99, isoCode: "RO", englishName: "Romania"),
        SystemCountry(code: 100, isoCode: "RU", englishName: "Russia"),
        SystemCountry(code: 101, isoCode: "RS", englishName: "Serbia"),
        SystemCountry(code: 102, isoCode: "SK", englishName: "Slovakia"),
        SystemCountry(code: 103, isoCode: "SI", englishName: "Slovenia"),
        SystemCountry(code: 104, isoCode: "ZA", englishName: "South Africa"),
        SystemCountry(code: 105, isoCode: "ES", englishName: "Spain"),
        SystemCountry(code: 106, isoCode: "SZ", englishName: "Swaziland"),
        SystemCountry(code: 107, isoCode: "SE", englishName: "Sweden"),
        SystemCountry(code: 108, isoCode: "CH", englishName: "Switzerland"),
        SystemCountry(code: 109, isoCode: "TR", englishName: "Turkey"),
        SystemCountry(code: 110, isoCode: "GB", englishName: "United Kingdom"),
        SystemCountry(code: 111, isoCode: "ZM", englishName: "Zambia"),
        SystemCountry(code: 112, isoCode: "ZW", englishName: "Zimbabwe"),
        SystemCountry(code: 113, isoCode: "AZ", englishName: "Azerbaijan"),
        SystemCountry(code: 114, isoCode: "MR", englishName: "Mauritania"),
        SystemCountry(code: 115, isoCode: "ML", englishName: "Mali"),
        SystemCountry(code: 116, isoCode: "NE", englishName: "Niger"),
        SystemCountry(code: 117, isoCode: "TD", englishName: "Chad"),
        SystemCountry(code: 118, isoCode: "SD", englishName: "Sudan"),
        SystemCountry(code: 119, isoCode: "ER", englishName: "Eritrea"),
        SystemCountry(code: 120, isoCode: "DJ", englishName: "Djibouti"),
        SystemCountry(code: 121, isoCode: "SO", englishName: "Somalia"),
        SystemCountry(code: 122, isoCode: "AD", englishName: "Andorra"),
        SystemCountry(code: 123, isoCode: "GI", englishName: "Gibraltar"),
        SystemCountry(code: 124, isoCode: "GG", englishName: "Guernsey"),
        SystemCountry(code: 125, isoCode: "IM", englishName: "Isle of Man"),
        SystemCountry(code: 126, isoCode: "JE", englishName: "Jersey"),
        SystemCountry(code: 127, isoCode: "MC", englishName: "Monaco"),
        SystemCountry(code: 128, isoCode: "TW", englishName: "Taiwan"),
        SystemCountry(code: 136, isoCode: "KR", englishName: "South Korea"),
        SystemCountry(code: 144, isoCode: "HK", englishName: "Hong Kong"),
        SystemCountry(code: 145, isoCode: "MO", englishName: "Macau"),
        SystemCountry(code: 152, isoCode: "ID", englishName: "Indonesia"),
        SystemCountry(code: 153, isoCode: "SG", englishName: "Singapore"),
        SystemCountry(code: 154, isoCode: "TH", englishName: "Thailand"),
        SystemCountry(code: 155, isoCode: "PH", englishName: "Philippines"),
        SystemCountry(code: 156, isoCode: "MY", englishName: "Malaysia"),
        SystemCountry(code: 160, isoCode: "CN", englishName: "China"),
        SystemCountry(code: 168, isoCode: "AE", englishName: "United Arab Emirates"),
        SystemCountry(code: 169, isoCode: "IN", englishName: "India"),
        SystemCountry(code: 170, isoCode: "EG", englishName: "Egypt"),
        SystemCountry(code: 171, isoCode: "OM", englishName: "Oman"),
        SystemCountry(code: 172, isoCode: "QA", englishName: "Qatar"),
        SystemCountry(code: 173, isoCode: "KW", englishName: "Kuwait"),
        SystemCountry(code: 174, isoCode: "SA", englishName: "Saudi Arabia"),
        SystemCountry(code: 175, isoCode: "SY", englishName: "Syria"),
        SystemCountry(code: 176, isoCode: "BH", englishName: "Bahrain"),
        SystemCountry(code: 177, isoCode: "JO", englishName: "Jordan"),
        SystemCountry(code: 184, isoCode: "SM", englishName: "San Marino"),
        SystemCountry(code: 185, isoCode: "VA", englishName: "Vatican City"),
        SystemCountry(code: 186, isoCode: "BM", englishName: "Bermuda"),
    ]
}

// MARK: - Language

/// The twelve console languages, the value zk_set_language() takes.
enum SystemLanguage: Int, CaseIterable, Identifiable {
    case japanese = 0
    case english = 1
    case french = 2
    case german = 3
    case italian = 4
    case spanish = 5
    case simplifiedChinese = 6
    case korean = 7
    case dutch = 8
    case portuguese = 9
    case russian = 10
    case traditionalChinese = 11

    var id: Int { rawValue }

    /// The language's own name, the way the console's picker shows it.
    var nativeName: String {
        switch self {
        case .japanese: return "日本語"
        case .english: return "English"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        case .spanish: return "Español"
        case .simplifiedChinese: return "简体中文"
        case .korean: return "한국어"
        case .dutch: return "Nederlands"
        case .portuguese: return "Português"
        case .russian: return "Русский"
        case .traditionalChinese: return "繁體中文"
        }
    }

    /// The app-language name (Localizable.strings), e.g. "Japanese" / "日语".
    var localizedName: String {
        switch self {
        case .japanese: return L10n.tr("Japanese")
        case .english: return L10n.tr("English")
        case .french: return L10n.tr("French")
        case .german: return L10n.tr("German")
        case .italian: return L10n.tr("Italian")
        case .spanish: return L10n.tr("Spanish")
        case .simplifiedChinese: return L10n.tr("Simplified Chinese")
        case .korean: return L10n.tr("Korean")
        case .dutch: return L10n.tr("Dutch")
        case .portuguese: return L10n.tr("Portuguese")
        case .russian: return L10n.tr("Russian")
        case .traditionalChinese: return L10n.tr("Traditional Chinese")
        }
    }

    /// "English (English)" reads badly, so a name identical to the native one
    /// is shown once; every other pair is "English name (native name)".
    var title: String {
        localizedName == nativeName ? nativeName : "\(localizedName) (\(nativeName))"
    }
}

// MARK: - System clock

/// Where the emulated console's clock comes from (zk_set_clock()).
enum SystemClockType: String, CaseIterable, Identifiable {
    /// The host device's clock: the console follows the iPhone/iPad.
    case device
    /// A fixed date and time the user picks; the console clock never moves.
    case simulated

    var id: String { rawValue }

    var title: String {
        switch self {
        case .device: return L10n.tr("Device clock")
        case .simulated: return L10n.tr("Simulated clock")
        }
    }
}

enum SystemClock {
    /// Seconds from 1900-01-01 (the console epoch) to 1970-01-01 (the Unix
    /// epoch).
    static let unixEpochOffset: TimeInterval = 2_208_988_800

    /// The ABI value for "follow the device clock".
    static let deviceClockMillis: Int64 = -1

    /// Milliseconds since 1900-01-01 for a fixed clock, the value
    /// zk_set_clock() takes (a negative value means the device clock).
    static func millisSince1900(from date: Date) -> Int64 {
        Int64(((date.timeIntervalSince1970 + unixEpochOffset) * 1000).rounded())
    }

    /// The Date for a fixed clock value, used when the picker opens.
    static func date(fromMillisSince1900 millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000 - unixEpochOffset)
    }

    /// The fixed time shown before the user picks one: 2000-01-01 13:00:01,
    /// the reference settings page's own example time.
    static var defaultSimulatedDate: Date {
        var components = DateComponents()
        components.year = 2000
        components.month = 1
        components.day = 1
        components.hour = 13
        components.minute = 0
        components.second = 1
        return Calendar(identifier: .gregorian).date(from: components) ?? Date()
    }
}

// MARK: - Birthday

/// The console birthday (zk_set_birthday(month, day)); the console table has
/// month 1-12 and day 1-31 and no year.
enum SystemBirthday {
    static let months = 1...12
    static let days = 1...31

    static func isValid(month: Int, day: Int) -> Bool {
        months.contains(month) && days.contains(day)
    }

    static func clamped(month: Int, day: Int) -> (month: Int, day: Int) {
        (min(max(month, 1), 12), min(max(day, 1), 31))
    }

    /// "January" / "一月", localized through the system locale of the app's
    /// language.
    static func monthTitle(_ month: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentLanguage == .simplifiedChinese
                                   ? "zh_Hans" : "en_US")
        // DateFormatter.monthSymbols is optional on Apple platforms and
        // non-optional on Linux Swift; handle both without a warning.
        let symbols: [String]
        #if canImport(Darwin)
        symbols = formatter.monthSymbols ?? []
        #else
        symbols = formatter.monthSymbols
        #endif
        guard month >= 1, month <= symbols.count else { return String(month) }
        return symbols[month - 1]
    }
}

// MARK: - Console profile (0.5.0 final)

/// The console identity the System page edits: the user name, the MAC address,
/// the play coins and the step counter. The device ID is read-only (it comes
/// from the runtime with zk_console_id) and therefore has no stored value here.
///
/// The values are the console's own: the name is the UTF-16 name a cfg block
/// reports (at most 10 characters), the MAC is the address the shared config
/// page reports, the play coins are 0...300 and the step counter is the hourly
/// steps value 0...65535. Each applies to the next game load.
enum SystemProfile {
    static let usernameDefault = "Zakuro"
    static let usernameMaximumUTF16 = 10
    /// The current core default: the shared page writes 40:F4:07:00:00:01.
    static let macDefault = "40:F4:07:00:00:01"
    static let playCoinsDefault = 42
    static let playCoinsRange = 0...300
    static let stepsPerHourDefault = 0
    static let stepsPerHourRange = 0...65535

    /// The console user name: control characters are dropped and the value is
    /// truncated to the console's 10 UTF-16 units (an emoji counts as two).
    static func sanitizedUsername(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        var result = String(String.UnicodeScalarView(scalars))
        while result.utf16.count > usernameMaximumUTF16, !result.isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Canonical upper-case colon form (AA:BB:CC:DD:EE:FF), or nil when the
    /// text is not exactly six hex bytes; ":" "-" and spaces are accepted as
    /// separators.
    static func normalizedMAC(_ raw: String) -> String? {
        let separators: Set<Character> = [":", "-", " ", "\t"]
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isHexDigit || separators.contains($0) }) else {
            return nil
        }
        let hex = Array(trimmed.filter { $0.isHexDigit }.uppercased())
        guard hex.count == 12 else { return nil }
        var pairs: [String] = []
        pairs.reserveCapacity(6)
        var index = 0
        while index < 12 {
            pairs.append(String(hex[index]) + String(hex[index + 1]))
            index += 2
        }
        return pairs.joined(separator: ":")
    }

    /// The read-only device ID the runtime reports, as the System row shows it.
    static func formattedConsoleID(_ value: UInt64) -> String {
        String(format: "0x%016llX", value)
    }

    static func clampedPlayCoins(_ value: Int) -> Int {
        min(max(value, playCoinsRange.lowerBound), playCoinsRange.upperBound)
    }

    static func clampedStepsPerHour(_ value: Int) -> Int {
        min(max(value, stepsPerHourRange.lowerBound), stepsPerHourRange.upperBound)
    }
}

// MARK: - Shared font (0.5.0 final)

/// The character set of the bundled shared font the console's own text uses
/// (0.5.0 final). The runtime exposes the console's shared font (home menu,
/// applets and titles draw with it); on a phone there is no console font, so the
/// app bundles OFL subsets and picks one by language:
/// - Japanese: JIS X 0208 subset (Noto Sans JP).
/// - Simplified Chinese: GB2312 subset (Noto Sans SC), for Chinese fan
///   translations that draw simplified Chinese through the shared font.
/// The value becomes the runtime's ZAKURO_SHARED_FONT_LANG before the app loads
/// a game; the runtime reads it once per app launch, so a change applies after
/// the app is restarted.
enum SharedFontLanguage: String, Codable, CaseIterable, Identifiable {
    /// The shipped default: follow the system/App language. Chinese systems use
    /// the Simplified Chinese bundled font, Japanese systems the Japanese one;
    /// every other language uses Japanese (the console default).
    case automatic = "auto"
    case japanese = "jp"
    case simplifiedChinese = "sc"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return L10n.tr("Automatic")
        case .japanese: return L10n.tr("Japanese")
        case .simplifiedChinese: return L10n.tr("Simplified Chinese")
        }
    }

    var detail: String {
        switch self {
        case .automatic:
            return L10n.tr("Uses Simplified Chinese on Chinese systems and Japanese otherwise.")
        case .japanese:
            return L10n.tr("The console's own text uses the JIS X 0208 Japanese character set.")
        case .simplifiedChinese:
            return L10n.tr("The GB2312 Chinese character set, for Chinese fan translations.")
        }
    }

    /// The language the runtime should use for this setting. Automatic follows
    /// the first system/App language: zh* -> Simplified Chinese, everything else
    /// (including ja*) -> Japanese.
    static func systemLanguageIdentifiers() -> [String] {
        Locale.preferredLanguages
    }

    func resolved(systemLanguageIdentifiers: [String] = SharedFontLanguage.systemLanguageIdentifiers())
        -> SharedFontLanguage {
        guard self == .automatic else { return self }
        guard let identifier = systemLanguageIdentifiers
            .first(where: { !$0.isEmpty })?
            .lowercased() else {
            return .japanese
        }
        if identifier.hasPrefix("zh") { return .simplifiedChinese }
        return .japanese
    }
}

// MARK: - Texture sampling

/// The global texture sampler override, the value zk_set_texture_sampling()
/// takes. Game keeps the title's own magnify/minify filters.
enum TextureSampling: Int, CaseIterable, Identifiable {
    case game = 0
    case nearest = 1
    case linear = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .game: return L10n.tr("Controlled by the game")
        case .nearest: return L10n.tr("Nearest")
        case .linear: return L10n.tr("Linear")
        }
    }

    var detail: String {
        switch self {
        case .game:
            return L10n.tr("Default: each texture keeps the game's own filter (safest).")
        case .nearest:
            return L10n.tr("Nearest-neighbour filtering: sharp, blocky texels. Good for pixel art.")
        case .linear:
            return L10n.tr("Linear filtering: smoother texels. Helps harsh-looking textures.")
        }
    }
}

// MARK: - Internal resolution

/// The internal 3D render resolution (Settings -> Graphics), the value
/// zk_set_render_scale() takes. The runtime accepts 1...10 since patch 0030.
///
/// Auto fits the console's 400x240 screens to the device: the largest whole
/// multiplier whose output still fits the screen in pixels, clamped to 1...10
/// and recomputed when the device turns. Native is the console's own 400x240
/// (1x); 2x...10x multiply both axes.
enum RenderResolution: String, CaseIterable, Identifiable {
    case auto
    case native
    case x2
    case x3
    case x4
    case x5
    case x6
    case x7
    case x8
    case x9
    case x10

    var id: String { rawValue }

    /// The whole multiplier, nil for automatic.
    var multiplier: Int? {
        switch self {
        case .auto: return nil
        case .native: return 1
        case .x2: return 2
        case .x3: return 3
        case .x4: return 4
        case .x5: return 5
        case .x6: return 6
        case .x7: return 7
        case .x8: return 8
        case .x9: return 9
        case .x10: return 10
        }
    }

    /// 5x and above cost a lot of GPU time and memory; the row says so.
    var isVeryDemanding: Bool { (multiplier ?? 1) >= 5 }

    /// "Auto (screen size)", "Native (400×240)", "2× (800×480)"...
    var title: String {
        switch self {
        case .auto:
            return L10n.tr("Auto (screen size)")
        case .native:
            return L10n.tr("Native (400×240)")
        default:
            guard let scale = multiplier else { return L10n.tr("Auto (screen size)") }
            return L10n.format("%ld× (%ld×%ld)", scale, 400 * scale, 240 * scale)
        }
    }

    var detail: String {
        if self == .auto {
            return L10n.tr("Fits the 3DS picture at the largest whole scale the screen can show.")
        }
        if isVeryDemanding {
            return L10n.tr("Very heavy on performance and memory. Expect a much lower frame rate.")
        }
        return L10n.tr("Sharper but costs GPU time; applies after reloading the game.")
    }

    /// The automatic choice: floor(min(width / 400, height / 240)), clamped to
    /// the runtime's 1...10. Width/height are the current presentation's screen
    /// pixels, so the value follows the device orientation.
    static func autoScale(screenWidth: Int, screenHeight: Int) -> Int {
        let horizontal = max(screenWidth, 1) / 400
        let vertical = max(screenHeight, 1) / 240
        return min(max(min(horizontal, vertical), 1), 10)
    }

    /// The scale this choice asks for right now (1...10).
    func effectiveScale(screenWidth: Int, screenHeight: Int) -> Int {
        multiplier ?? Self.autoScale(screenWidth: screenWidth, screenHeight: screenHeight)
    }
}

// MARK: - Small screen position

/// Where the small lower screen sits inside the landscape "Large screen"
/// layout. The eight places mirror the reference settings page; the default is
/// the lower right, the shipped presenter arrangement (ABI 5).
enum SmallScreenPosition: String, CaseIterable, Identifiable {
    case topRight
    case middleRight
    case bottomRight
    case topLeft
    case middleLeft
    case bottomLeft
    case top
    case bottom

    var id: String { rawValue }

    static let shippedDefault: SmallScreenPosition = .bottomRight

    var title: String {
        switch self {
        case .topRight: return L10n.tr("Top right")
        case .middleRight: return L10n.tr("Middle right")
        case .bottomRight: return L10n.tr("Bottom right (default)")
        case .topLeft: return L10n.tr("Top left")
        case .middleLeft: return L10n.tr("Middle left")
        case .bottomLeft: return L10n.tr("Bottom left")
        case .top: return L10n.tr("Top")
        case .bottom: return L10n.tr("Bottom")
        }
    }

    var detail: String {
        if self == .shippedDefault {
            return L10n.tr("The shipped arrangement: small screen at the lower right.")
        }
        return L10n.tr("Places the small screen at this point of the large screen; the large screen keeps its size.")
    }
}

// MARK: - Camera

/// Where the emulated cameras' picture comes from (0.5.0 final): a blank frame,
/// a still picture chosen from the photo library, or this device's real camera,
/// captured live while the game runs.
enum CameraSource: String, Codable, CaseIterable, Identifiable {
    case none
    case picture
    case device

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return L10n.tr("Blank")
        case .picture: return L10n.tr("Picture")
        case .device: return L10n.tr("Camera")
        }
    }

    var detail: String {
        switch self {
        case .none:
            return L10n.tr("The cameras see a blank (black) frame.")
        case .picture:
            return L10n.tr("The cameras see the chosen picture; applies after reloading the game.")
        case .device:
            return L10n.tr("The cameras show this device's camera live while a game runs (no restart).")
        }
    }
}

/// Which physical camera one emulated camera uses when its source is Camera
/// (0.5.0 final). The default follows the console: the inner camera uses the
/// front camera and the two outer cameras use the back camera. A back camera
/// with several lenses lets the user pick the ultra-wide or telephoto lens.
enum CameraDevicePreference: String, Codable, CaseIterable, Identifiable {
    case defaultDevice
    case front
    case backWide
    case backUltraWide
    case backTelephoto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultDevice: return L10n.tr("Default")
        case .front: return L10n.tr("Front camera")
        case .backWide: return L10n.tr("Back camera")
        case .backUltraWide: return L10n.tr("Back ultra-wide camera")
        case .backTelephoto: return L10n.tr("Back telephoto camera")
        }
    }

    /// The console camera this preference follows: the inner camera faces the
    /// player (front), the outer cameras face away (back).
    func resolved(for slot: CameraSlot) -> CameraDeviceRole {
        switch self {
        case .defaultDevice:
            return slot == .inner ? .front : .backWide
        case .front:
            return .front
        case .backWide:
            return .backWide
        case .backUltraWide:
            return .backUltraWide
        case .backTelephoto:
            return .backTelephoto
        }
    }
}

/// The physical camera a slot ended up using.
enum CameraDeviceRole: String, CaseIterable, Identifiable {
    case front
    case backWide
    case backUltraWide
    case backTelephoto

    var id: String { rawValue }

    var isBack: Bool { self != .front }
}

/// How the camera picture is flipped before it is handed to the runtime
/// (0.5.0-beta1). The runtime receives the already-flipped RGBA frame; the
/// emulated cameras all see the same picture.
enum CameraFlip: String, Codable, CaseIterable, Identifiable {
    case none
    case horizontal
    case vertical
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return L10n.tr("None")
        case .horizontal: return L10n.tr("Horizontal flip")
        case .vertical: return L10n.tr("Vertical flip")
        case .both: return L10n.tr("Flip both")
        }
    }

    var detail: String {
        switch self {
        case .none: return L10n.tr("The picture is used as it is.")
        case .horizontal: return L10n.tr("Mirror the picture left to right.")
        case .vertical: return L10n.tr("Mirror the picture top to bottom.")
        case .both: return L10n.tr("Turn the picture upside down (both flips).")
        }
    }

    var flipsHorizontally: Bool { self == .horizontal || self == .both }
    var flipsVertically: Bool { self == .vertical || self == .both }
}

/// One of the three emulated cameras. The raw value is the slot number the
/// per-camera C ABI takes: zk_set_camera_frame(camera, ...) / zk_clear_camera_frame(camera).
enum CameraSlot: Int, CaseIterable, Identifiable {
    case inner = 0
    case outerLeft = 1
    case outerRight = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .inner: return L10n.tr("Inner camera")
        case .outerLeft: return L10n.tr("Outer left camera")
        case .outerRight: return L10n.tr("Outer right camera")
        }
    }

    /// File name of this camera's still picture under Documents/Camera.
    var pictureFileName: String {
        switch self {
        case .inner: return "inner.png"
        case .outerLeft: return "outer_left.png"
        case .outerRight: return "outer_right.png"
        }
    }
}

/// One camera's persisted settings (0.5.0-beta1): what it sees and how the
/// picture is flipped. The picture itself lives in Documents/Camera.
struct CameraSlotSettings: Codable, Equatable {
    var source: CameraSource
    var flip: CameraFlip
    /// Which physical camera to use while source is Camera.
    var device: CameraDevicePreference

    init(source: CameraSource = .none,
         flip: CameraFlip = .none,
         device: CameraDevicePreference = .defaultDevice) {
        self.source = source
        self.flip = flip
        self.device = device
    }

    enum CodingKeys: String, CodingKey {
        case source
        case flip
        case device
    }

    /// Tolerates an older or partially written value: an unknown source/flip/
    /// device reads as blank/none/default, never as a broken state.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sourceRaw = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        let flipRaw = try container.decodeIfPresent(String.self, forKey: .flip) ?? ""
        let deviceRaw = try container.decodeIfPresent(String.self, forKey: .device) ?? ""
        source = CameraSource(rawValue: sourceRaw) ?? .none
        flip = CameraFlip(rawValue: flipRaw) ?? .none
        device = CameraDevicePreference(rawValue: deviceRaw) ?? .defaultDevice
    }
}

/// The three cameras' settings, persisted as one Codable value.
struct CameraSettings: Codable, Equatable {
    var inner: CameraSlotSettings
    var outerLeft: CameraSlotSettings
    var outerRight: CameraSlotSettings

    init(inner: CameraSlotSettings = CameraSlotSettings(),
         outerLeft: CameraSlotSettings = CameraSlotSettings(),
         outerRight: CameraSlotSettings = CameraSlotSettings()) {
        self.inner = inner
        self.outerLeft = outerLeft
        self.outerRight = outerRight
    }

    /// 0.5.1 default, keyed to the real CAMU slots: AR titles read the outer
    /// cameras (the reported AR title uses outer-right), so both outer slots use
    /// the live front camera (phone lying flat still has a picture) and the inner
    /// camera stays blank. The outer slots are both live-front by default, but
    /// only one physical camera is captured; the image is shown on both outer
    /// sources, and each camera can explicitly choose Default/Front/Back (and
    /// back lenses when present) in Settings.
    static let shippedDefault = CameraSettings(
        inner: CameraSlotSettings(),
        outerLeft: CameraSlotSettings(source: .device, device: .front),
        outerRight: CameraSlotSettings(source: .device, device: .front)
    )

    /// The 0.5.0 shipped default (all cameras blank), used to migrate a stored
    /// default untouched by the user to the current live-camera default.
    static let legacyShippedDefault = CameraSettings()

    /// The 0.5.1 first shipped default (all three live-front), also migrated to
    /// the current outer-focused default so an install from that build gets the
    /// corrected slots without the user editing Settings.
    static let legacyLiveFrontShippedDefault = CameraSettings(
        inner: CameraSlotSettings(source: .device, device: .front),
        outerLeft: CameraSlotSettings(source: .device, device: .front),
        outerRight: CameraSlotSettings(source: .device, device: .front)
    )

    /// Camera migration for an upgraded install:
    /// - the old all-blank or all-live-front shipped defaults become the current
    ///   default (inner blank, both outer slots live front);
    /// - the old "only the inner camera is live, both outer slots blank" setup
    ///   also becomes the current default (that inner stream was useless to the
    ///   reported AR title);
    /// - otherwise blank outer slots are filled with the outer default while
    ///   every explicit non-blank choice (inner or outer) is kept.
    static func migratingLegacyConfiguration(_ settings: CameraSettings) -> CameraSettings {
        if settings == legacyShippedDefault
            || settings == legacyLiveFrontShippedDefault
            || (settings.inner.source == .device
                && settings.outerLeft == CameraSlotSettings()
                && settings.outerRight == CameraSlotSettings()) {
            return shippedDefault
        }
        var migrated = settings
        if migrated.outerLeft == CameraSlotSettings() {
            migrated.outerLeft = shippedDefault.outerLeft
        }
        if migrated.outerRight == CameraSlotSettings() {
            migrated.outerRight = shippedDefault.outerRight
        }
        return migrated
    }

    subscript(slot: CameraSlot) -> CameraSlotSettings {
        get {
            switch slot {
            case .inner: return inner
            case .outerLeft: return outerLeft
            case .outerRight: return outerRight
            }
        }
        set {
            switch slot {
            case .inner: inner = newValue
            case .outerLeft: outerLeft = newValue
            case .outerRight: outerRight = newValue
            }
        }
    }
}

// MARK: - Runtime snapshot

/// Everything the runtime needs from the System/Graphics settings for one load.
/// Built on the main thread and handed to the runtime queue, so no setting is
/// read across threads while a load runs.
struct SystemSettingsSnapshot: Equatable {
    var region: SystemRegion
    var countryCode: Int
    var language: SystemLanguage
    /// Milliseconds since 1900-01-01, or a negative value for the device clock.
    var clockMillis: Int64
    var birthdayMonth: Int
    var birthdayDay: Int
    var textureSampling: TextureSampling
    var disableRightEye: Bool
    /// 0.5.0 final: emulate a New Nintendo 3DS instead of an Old 3DS
    /// (zk_set_new3ds; read by the next zk_create).
    var new3DS: Bool
    /// 0.5.0 final console profile: the user name the cfg block reports
    /// (zk_set_username), the MAC address the shared page reports (zk_set_mac),
    /// the play coins and the step counter (zk_set_play_coins /
    /// zk_set_steps_per_hour). All read by the next load.
    var username: String
    var macAddress: String
    var playCoins: Int
    var stepsPerHour: Int

    static let shippedDefault = SystemSettingsSnapshot(
        region: .auto,
        countryCode: SystemCountry.unitedStates.code,
        language: .english,
        clockMillis: SystemClock.deviceClockMillis,
        birthdayMonth: 1,
        birthdayDay: 1,
        textureSampling: .game,
        disableRightEye: false,
        new3DS: false,
        username: SystemProfile.usernameDefault,
        macAddress: SystemProfile.macDefault,
        playCoins: SystemProfile.playCoinsDefault,
        stepsPerHour: SystemProfile.stepsPerHourDefault
    )
}

// MARK: - Custom texture packs

/// One installed replacement texture pack: the runtime reads the pack at
/// Documents/data/<TITLEID>/mods/<TITLEID>/textures when a title loads (the
/// Citra/Azahar layout). Settings -> Graphics -> Custom textures lists these and
/// lets the user enable or disable one per game. Disabling renames the folder to
/// textures.disabled, which the runtime does not read, so the choice persists on
/// disk and applies the next time the game is loaded/reloaded.
struct TexturePackStatus: Equatable, Identifiable {
    /// The title id this pack belongs to (16 upper-case hex digits).
    let titleID: String
    /// The enabled or disabled pack folder backing this row.
    let folderURL: URL
    let pictureCount: Int
    let hasManifest: Bool
    /// Whether the folder is the active textures folder (the runtime reads it).
    let isEnabled: Bool

    var id: String { titleID }

    /// Only folders that actually contain a pack are listed.
    var isInstalled: Bool { pictureCount > 0 || hasManifest }

    /// The runtime's active pack folder for one title.
    static func folderURL(documents: URL, titleID: String) -> URL {
        documents
            .appendingPathComponent("data", isDirectory: true)
            .appendingPathComponent(titleID.uppercased(), isDirectory: true)
            .appendingPathComponent("mods", isDirectory: true)
            .appendingPathComponent(titleID.uppercased(), isDirectory: true)
            .appendingPathComponent("textures", isDirectory: true)
    }

    /// The disabled pack folder: a rename of the active folder that the runtime
    /// never reads.
    static func disabledFolderURL(documents: URL, titleID: String) -> URL {
        folderURL(documents: documents, titleID: titleID)
            .appendingPathExtension("disabled")
    }

    /// Every installed pack under Documents/data, active or disabled, sorted by
    /// title id. A pack with both folders present is listed once (the active one
    /// wins).
    static func installed(documents: URL, limit: Int = 20_000) -> [TexturePackStatus] {
        let fileManager = FileManager.default
        let dataURL = documents.appendingPathComponent("data", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: dataURL.path) else {
            return []
        }
        var result: [TexturePackStatus] = []
        for name in names.sorted() {
            let titleID = name.uppercased()
            guard titleID.count == 16,
                  titleID.allSatisfy({ $0.isHexDigit }) else { continue }
            let active = folderURL(documents: documents, titleID: titleID)
            let disabled = disabledFolderURL(documents: documents, titleID: titleID)
            if fileManager.fileExists(atPath: active.path) {
                if let status = inspect(folder: active, titleID: titleID,
                                        isEnabled: true, limit: limit),
                   status.isInstalled {
                    result.append(status)
                }
            } else if fileManager.fileExists(atPath: disabled.path) {
                if let status = inspect(folder: disabled, titleID: titleID,
                                        isEnabled: false, limit: limit),
                   status.isInstalled {
                    result.append(status)
                }
            }
        }
        return result
    }

    /// Enables or disables a pack by renaming its folder. Returns a user-facing
    /// error, nil on success.
    func setEnabled(_ enabled: Bool, documents: URL) -> String? {
        let fileManager = FileManager.default
        let active = TexturePackStatus.folderURL(documents: documents, titleID: titleID)
        let disabled = TexturePackStatus.disabledFolderURL(documents: documents, titleID: titleID)
        do {
            if enabled {
                guard !fileManager.fileExists(atPath: active.path) else { return nil }
                guard fileManager.fileExists(atPath: disabled.path) else {
                    return L10n.tr("The texture pack folder is missing.")
                }
                try fileManager.createDirectory(at: active.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                try fileManager.moveItem(at: disabled, to: active)
            } else {
                guard fileManager.fileExists(atPath: active.path) else { return nil }
                guard !fileManager.fileExists(atPath: disabled.path) else {
                    return L10n.tr("A disabled copy of this texture pack already exists.")
                }
                try fileManager.createDirectory(at: disabled.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                try fileManager.moveItem(at: active, to: disabled)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func inspect(folder: URL,
                                titleID: String,
                                isEnabled: Bool,
                                limit: Int) -> TexturePackStatus? {
        let fileManager = FileManager.default
        let hasManifest = fileManager.fileExists(
            atPath: folder.appendingPathComponent("pack.json", isDirectory: false).path)
        var pictures = 0
        if let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            var visited = 0
            for case let url as URL in enumerator {
                visited += 1
                if visited > limit { break }
                if url.pathExtension.lowercased() == "png" { pictures += 1 }
            }
        }
        return TexturePackStatus(titleID: titleID,
                                 folderURL: folder,
                                 pictureCount: pictures,
                                 hasManifest: hasManifest,
                                 isEnabled: isEnabled)
    }
}

