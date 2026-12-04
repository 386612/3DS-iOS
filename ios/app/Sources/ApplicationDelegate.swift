//
//  ApplicationDelegate.swift
//  3ds2apple
//
//  Minimal UIKit application delegate for the SwiftUI lifecycle. It exists so
//  the Screen direction choice in Settings -> Layout can restrict which
//  orientations the app supports; everything else stays in the SwiftUI views.
//

import SwiftUI
import UIKit
import UserNotifications

/// Applies the Screen direction preference.
enum AppOrientation {
    /// Supported orientations for a direction.
    static func mask(for direction: ScreenDirection) -> UIInterfaceOrientationMask {
        switch direction {
        case .automatic: return .all
        case .portrait: return .portrait
        case .landscape: return .landscape
        }
    }

    /// A temporary mask set by an editor (for example a landscape custom
    /// screen layout editor forcing landscape), or nil for the Settings mask.
    private static var overrideMask: UIInterfaceOrientationMask?

    /// The mask the application delegate reports.
    static func currentMask() -> UIInterfaceOrientationMask {
        overrideMask ?? mask(for: AppSettings.shared.screenDirection)
    }

    /// Forces one mask while an editor is presented (round 0.1.6).
    static func beginOverride(_ mask: UIInterfaceOrientationMask) {
        overrideMask = mask
        request(mask)
    }

    /// Drops the override and returns to the Settings orientation mask.
    static func endOverride() {
        overrideMask = nil
        request(mask(for: AppSettings.shared.screenDirection))
    }

    /// Asks the active window scene to move to the preferred orientation and to
    /// re-evaluate the supported mask. Called when the setting changes.
    static func apply(_ direction: ScreenDirection) {
        AppLog.log("[3ds2apple] screen direction: %@", direction.rawValue)
        request(mask(for: direction))
    }

    private static func request(_ preferred: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            return
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: preferred))
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

/// Application delegate handed to SwiftUI through `UIApplicationDelegateAdaptor`.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Update notifications are local (UpdateChecker); the delegate shows
        // them while the app is in the foreground too, because the daily check
        // runs when ContentView appears.
        UNUserNotificationCenter.current().delegate = self
        // Documents/Skin Imports is the desktop launcher's skin push folder.
        // Create it at launch (the launcher may write there before the page is
        // opened) and import anything already waiting; failures stay in the
        // folder and are logged, never crash.
        _ = SkinImportDirectoryInbox.shared.directory()
        SkinImportDirectoryInbox.shared.scanAndImport(appVersion: ControllerSkins.appVersion)
        return true
    }

    /// Shows the local update notification even when the app is foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        AppOrientation.currentMask()
    }

    /// Two external URL forms:
    /// - "Open in 3ds2apple" for a .manicskin/.deltaskin file: queue it for the
    ///   Skin management page (the only place that imports via the picker's
    ///   shared path). The document type declarations live in Info.plist.
    /// - 3ds2apple://settings/skin (CFBundleURLTypes): the launcher can push
    ///   packages into Documents/Skin Imports and then open the management page.
    func application(_ app: UIApplication,
                     open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        if url.isFileURL {
            SkinImportInbox.shared.enqueue(url)
            AppLog.log("[3ds2apple] controller skin: received a file to import")
            return true
        }
        if url.scheme?.lowercased() == "3ds2apple" {
            let host = url.host?.lowercased() ?? ""
            let path = url.path.lowercased()
            let isSkinPage = (host == "settings" && path == "/skin")
                || host == "skin"
                || path == "/skin"
            guard isSkinPage else { return false }
            SkinManagementRouter.shared.requestOpen()
            AppLog.log("[3ds2apple] skin management URL: opening the page")
            return true
        }
        return false
    }

    /// iOS warns before memory pressure turns into a termination. The runtime
    /// owns the large allocations (FCRAM, the software renderer, the GPU
    /// resources), so the shell cannot free much here; it records the warning so
    /// a device log and the exported diagnostics say whether a session ran
    /// through memory pressure.
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        AppMemoryPressure.shared.noteWarning()
        AppLog.log(
            "[3ds2apple] memory warning: the system is low on memory (warning %ld of this app run)",
            AppMemoryPressure.shared.count
        )
    }
}

/// Memory-pressure warnings observed during this app run. Diagnostics only: the
/// runtime owns the memory, the shell can only report what the system did.
final class AppMemoryPressure {
    static let shared = AppMemoryPressure()
    /// Number of `applicationDidReceiveMemoryWarning` callbacks this run.
    private(set) var count = 0

    func noteWarning() {
        count += 1
    }
}