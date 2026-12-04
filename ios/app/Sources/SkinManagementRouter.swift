//
//  SkinManagementRouter.swift
//  3ds2apple
//
//  Deep-link bridge for "3ds2apple://settings/skin" (the desktop launcher can
//  push packages into Documents/Skin Imports and then open the management page).
//  The app delegate may receive the URL before the SwiftUI page has subscribed,
//  so the request is kept pending until HomeView/GameView consumes it.
//

import Foundation

extension Notification.Name {
    /// Posted when an external 3ds2apple://settings/skin URL asks for the page.
    static let openSkinManagement = Notification.Name("3ds2apple.openSkinManagement")
}

final class SkinManagementRouter {
    static let shared = SkinManagementRouter()

    private let lock = NSLock()
    private var pending = false

    /// The app delegate's URL callback: mark the request and notify any page
    /// that is already on screen.
    func requestOpen() {
        lock.lock()
        pending = true
        lock.unlock()
        NotificationCenter.default.post(name: .openSkinManagement, object: nil)
    }

    /// The Home page or the running game's Settings sheet takes the request
    /// exactly once. Returns true when a request was pending.
    func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasPending = pending
        pending = false
        return wasPending
    }
}
