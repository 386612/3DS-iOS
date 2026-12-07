//
//  L10nStub.swift
//  LocalPlay unit tests on a Linux host (no Combine): the minimal L10n surface
//  LocalPlayModel/LocalPlayErrorMessage use. On macOS the real Localization.swift
//  is compiled instead (run.sh picks one).
//

import Foundation

enum AppLanguage: String {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
}

enum L10n {
    static var currentLanguage: AppLanguage { .english }

    static func tr(_ source: String) -> String { source }

    static func format(_ source: String, _ arguments: CVarArg...) -> String {
        String(format: source, arguments: arguments)
    }
}
