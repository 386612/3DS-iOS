//
//  LocalPlayAutoLaunch.swift
//  3ds2apple
//
//  Headless launch hooks for the diagnostic Local Play page (0.6 P2-T2,
//  ported to 0.6.1 M1b). Same idea as DebugLaunch, compiled only into
//  diagnostic builds:
//
//    -autoRoomHost <port>     open a room on that port (0 = system picks one)
//    -autoRoomJoin <IP:port>  join that room
//    -autoRoomEcho <count>    once the room is up, send count x 1 KiB and poll
//    -autoRoomTimeout <secs>  echo wait budget (default 60)
//
//  The diagnostic page opens by itself (LocalPlayAutoPresenter) and the run
//  writes Documents/LocalPlayAutoResult-<host|join>.json for the host-side
//  simctl test to read back, then prints one line to the console.
//
//  The product shell does not define THREEDS2APPLE_DIAG_LOCAL_PLAY, so none of
//  this exists there; a normal launch reads no arguments and shows no page.
//

#if THREEDS2APPLE_DIAG_LOCAL_PLAY

import Foundation
import SwiftUI

/// One headless Local Play run requested on the command line.
enum LocalPlayAutoLaunch {
    enum Role: Equatable {
        case host(port: UInt16)
        case join(address: String)
    }

    struct Request {
        let role: Role
        /// 0 = no echo test, just host/join.
        let echoCount: UInt32
        /// How long the echo test may take before the result is written anyway.
        let timeout: TimeInterval
        /// "auto" when -autoRoomBind was passed: the join uses the diag
        /// Wi-Fi-source-bound relay (task-41). nil keeps the normal join.
        let bindSource: String?

        var roleName: String {
            switch role {
            case .host: return "host"
            case .join: return "join"
            }
        }
    }

    /// The request the app was launched with, or nil for a normal launch.
    static var request: Request? {
        parse(Array(CommandLine.arguments.dropFirst()))
    }

    static func parse(_ arguments: [String]) -> Request? {
        var role: Role?
        var echo: UInt32 = 0
        var timeout: TimeInterval = 60
        var bindSource: String?
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "-autoRoomHost":
                guard index + 1 < arguments.count, let port = UInt16(arguments[index + 1]) else { return nil }
                role = .host(port: port)
                index += 2
            case "-autoRoomJoin":
                guard index + 1 < arguments.count, !arguments[index + 1].isEmpty else { return nil }
                role = .join(address: arguments[index + 1])
                index += 2
            case "-autoRoomEcho":
                guard index + 1 < arguments.count, let count = UInt32(arguments[index + 1]) else { return nil }
                echo = count
                index += 2
            case "-autoRoomTimeout":
                guard index + 1 < arguments.count, let seconds = TimeInterval(arguments[index + 1]) else { return nil }
                timeout = seconds
                index += 2
            case "-autoRoomBind":
                bindSource = "auto"
                index += 1
            default:
                index += 1
            }
        }
        guard let role else { return nil }
        return Request(role: role, echoCount: echo, timeout: timeout, bindSource: bindSource)
    }

    /// Writes the run result into the app's Documents (the Simulator test reads
    /// it back with simctl get_app_container); returns the file URL, if any.
    @discardableResult
    static func writeResult(role: Role, payload: [String: Any]) -> URL? {
        let name: String
        switch role {
        case .host: name = "host"
        case .join: name = "join"
        }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("LocalPlayAuto: no Documents directory")
            return nil
        }
        let url = documents.appendingPathComponent("LocalPlayAutoResult-\(name).json")
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            print("LocalPlayAuto: result written to \(url.lastPathComponent)")
            return url
        } catch {
            print("LocalPlayAuto: could not write the result: \(error)")
            return nil
        }
    }
}

/// Presents the diagnostic Local Play page by itself when a headless auto run
/// was requested, so the Simulator screenshot and the page's onAppear see it.
/// Rendered as a zero-size layer in the app root; inert without arguments.
struct LocalPlayAutoPresenter: View {
    @State private var isPresented = LocalPlayAutoLaunch.request != nil
        || LocalPlayP2PAutoLaunch.request != nil

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(isPresented: $isPresented) {
                NavigationStack {
                    // task-38: the P2P spike has its own headless run
                    // (-p2pAutoHost / -p2pAutoJoin); room auto runs keep the
                    // original diagnostic page. A launch with both sets would
                    // be ambiguous, so the P2P request wins.
                    if LocalPlayP2PAutoLaunch.request != nil {
                        LocalPlayP2PSpikeView()
                    } else {
                        LocalPlayDiagnosticsPage()
                    }
                }
            }
    }
}

#endif
