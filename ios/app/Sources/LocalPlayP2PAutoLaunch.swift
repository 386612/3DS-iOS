//
//  LocalPlayP2PAutoLaunch.swift
//  3ds2apple
//
//  Diagnostic-only headless hooks for the P2P spike page (task-38). Compiled
//  only with THREEDS2APPLE_DIAG_LOCAL_PLAY; the product shell reads no such
//  arguments and does not contain this file's symbols.
//
//  Arguments (all optional):
//    -p2pAutoHost              start the P2P listener/advertising side
//    -p2pAutoJoin <name>       browse, find <name>, connect, then echo/relay
//    -p2pAutoRelay             use the room relay instead of raw echo
//    -p2pAutoTimeout <secs>    run budget (default 45, clamped 5...300)
//
//  The app opens the P2P spike page by itself (LocalPlayAutoPresenter in
//  LocalPlayAutoLaunch.swift), the page starts the run on appear, and the run
//  writes Documents/P2PspikeAutoResult-<host|join>.json plus app-log lines.
//

#if THREEDS2APPLE_DIAG_LOCAL_PLAY

import Foundation

enum LocalPlayP2PAutoLaunch {
    enum Role: Equatable {
        case host
        case join(name: String)

        var roleName: String {
            switch self {
            case .host: return "host"
            case .join: return "join"
            }
        }
    }

    struct Request {
        let role: Role
        let relay: Bool
        let timeout: TimeInterval

        var roleName: String { role.roleName }
        var modeName: String { relay ? "relay" : "echo" }
    }

    /// The run requested on the command line, or nil for a normal launch.
    static var request: Request? {
        parse(Array(CommandLine.arguments.dropFirst()))
    }

    static func parse(_ arguments: [String]) -> Request? {
        var role: Role?
        var relay = false
        var timeout: TimeInterval = 45
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "-p2pAutoHost":
                role = .host
                index += 1
            case "-p2pAutoJoin":
                guard index + 1 < arguments.count else { return nil }
                let name = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                role = .join(name: name)
                index += 2
            case "-p2pAutoRelay":
                relay = true
                index += 1
            case "-p2pAutoTimeout":
                guard index + 1 < arguments.count,
                      let seconds = TimeInterval(arguments[index + 1]),
                      seconds > 0 else { return nil }
                timeout = min(max(seconds, 5), 300)
                index += 2
            default:
                index += 1
            }
        }
        guard let role else { return nil }
        return Request(role: role, relay: relay, timeout: timeout)
    }

    /// Writes the run result into Documents; returns the file URL on success.
    @discardableResult
    static func writeResult(roleName: String, payload: [String: Any]) -> URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory,
                                                       in: .userDomainMask).first else {
            print("P2PspikeAuto: no Documents directory")
            return nil
        }
        let url = documents.appendingPathComponent("P2PspikeAutoResult-\(roleName).json")
        do {
            let data = try JSONSerialization.data(withJSONObject: payload,
                                                  options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            print("P2PspikeAuto: result written to \(url.lastPathComponent)")
            return url
        } catch {
            print("P2PspikeAuto: could not write the result: \(error)")
            return nil
        }
    }
}

#endif
