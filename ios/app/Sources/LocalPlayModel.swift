//
//  LocalPlayModel.swift
//  3ds2apple
//
//  Swift mirror of zk_room_status_json() schema 2 (0.6.1 Local Play) and the
//  pure helpers the product page, the diagnostics extras and the host tests
//  share: state/role/member/error decoding, address and port parsing, room name
//  and nickname defaults.
//
//  Foundation only (no Network/UIKit/Darwin/FFI) so ios/app/Tests/LocalPlayTests
//  compiles it on a host. LocalPlayCoordinator owns the FFI wrapper and the
//  permission probe; this file is the frozen schema contract with the Rust
//  runtime (design section 5.2, ios/ZakuroBridge.h).
//
//  Status JSON schema 2 shape:
//
//    {"schema":2,
//     "state":"off|hosting|joining|connected|failed|roomLost",
//     "role":"host|guest",
//     "room":{"name":"3ds2apple","port":24873,"protocol":1,"passwordRequired":false},
//     "address":"192.168.1.11:24873",
//     "members":[{"nickname":"player","game":"","mac":"02:5A:4B:00:00:01"}],
//     "error":{"kind":"none|permissionDenied|unreachable|timeout|refusedVersion|refusedPassword|refusedFull|refusedNickname|badAddress|portInUse|roomLost","message":""},
//     "elapsedMs":0,
//     "echo":{"sent":0,"received":0,"verified":0,"bytes":0}}
//
//  The page never shows the raw Rust error text: error.kind is mapped to
//  localized copy in LocalPlayErrorMessage.swift. The MAC and the protocol
//  version are diagnostics-only (product page shows nicknames/room name only).
//

import Foundation

// MARK: - Protocol constants

/// Frozen Local Play constants shared with the Rust room module and the UI.
enum LocalPlayProtocol {
    /// Room protocol version this build speaks (upstream zakuro room::VERSION).
    static let version = 1
    /// Default TCP port of the room server; the UI offers it and an empty field
    /// asks the runtime to pick a free one (port 0 at the C ABI).
    static let defaultPort: UInt16 = 24873
    /// Default room name when the field is left empty.
    static let defaultRoomName = "3ds2apple"
    /// Maximum room name length in UTF-8 bytes (kept short for Bonjour labels).
    static let maximumRoomNameBytes = 32
    /// Nickname when the console user name (Settings -> System) is empty.
    static let fallbackNickname = "player"
    /// Room join deadline implemented by the runtime (room.rs JOIN_TIMEOUT).
    static let joinTimeout: TimeInterval = 5
    /// Status polling interval for the page while it is visible.
    static let pollInterval: TimeInterval = 0.5
    /// How long the permission probe waits for the browser to become ready.
    static let permissionProbeTimeout: TimeInterval = 3
    /// Bonjour service type declared in NSBonjourServices (discovery list comes
    /// after the T0 spike; the probe and the host advert use this type).
    static let bonjourServiceType = "_3ds2apple._tcp"
}

// MARK: - Status document (schema 2)

/// The room states the runtime reports. An unknown future value decodes as
/// .off so a newer document cannot make the page refuse to render.
enum LocalPlayState: String, Codable, Hashable {
    case off
    case hosting
    case joining
    case connected
    case failed
    case roomLost
}

/// Which side of the room this device is. The runtime reports "none" while no
/// room exists (the other two values are the hosted/joined sides).
enum LocalPlayRole: String, Codable, Hashable {
    case none
    case host
    case guest
}

/// Structured error kinds (schema 2). The Swift UI maps these to localized
/// copy; rust's free-text message stays in the log/diagnostics only.
enum LocalPlayErrorKind: String, Codable, Hashable, CaseIterable {
    case none
    case permissionDenied
    case unreachable
    case timeout
    case refusedVersion
    case refusedPassword
    case refusedFull
    case refusedNickname
    case badAddress
    case portInUse
    case roomLost
    /// The runtime could not classify the failure (or a newer build added a
    /// kind this shell does not know yet): show the generic retry copy.
    case internalError = "internal"

    /// Whether the kind is a real failure (not the schema's "none" placeholder).
    var isFailure: Bool { self != .none }
}

/// One member of a Local Play room, as the room server reports it. The virtual
/// MAC is diagnostics-only; the product page shows the nickname.
struct LocalPlayMember: Decodable, Hashable, Identifiable {
    let nickname: String
    let game: String?
    let mac: String?

    var id: String { mac ?? nickname }
}

/// The room a session hosts or joined.
struct LocalPlayRoom: Decodable, Hashable {
    let name: String
    let port: Int
    let protocolVersion: Int?
    let passwordRequired: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case port
        case protocolVersion = "protocol"
        case passwordRequired
    }

    init(name: String, port: Int, protocolVersion: Int? = nil, passwordRequired: Bool? = false) {
        self.name = name
        self.port = port
        self.protocolVersion = protocolVersion
        self.passwordRequired = passwordRequired
    }

    /// Whether the room needs a password to join (schema default: false).
    var requiresPassword: Bool { passwordRequired ?? false }

    /// The room port as a usable UInt16, nil when the runtime reported 0.
    var effectivePort: UInt16? {
        guard port > 0, port <= Int(UInt16.max) else { return nil }
        return UInt16(port)
    }
}

/// The structured error block. An unknown future kind decodes as nil so the UI
/// falls back to the generic error copy instead of mislabelling it.
struct LocalPlayError: Decodable, Hashable {
    let kind: LocalPlayErrorKind?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case message
    }

    init(kind: LocalPlayErrorKind?, message: String? = nil) {
        self.kind = kind
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rawKind = try? container.decodeIfPresent(String.self, forKey: .kind),
           let rawKind {
            // Unknown future kinds fall back to the generic "internal" copy
            // instead of silently showing nothing (Lead decision, M1a merge).
            kind = LocalPlayErrorKind(rawValue: rawKind) ?? .internalError
        } else {
            kind = nil
        }
        message = try? container.decodeIfPresent(String.self, forKey: .message)
    }

    /// The kind as a failure, nil for the "none" placeholder.
    var failureKind: LocalPlayErrorKind? {
        guard let kind, kind.isFailure else { return nil }
        return kind
    }
}

/// The diagnostics echo counters the runtime keeps (diag builds only).
struct LocalPlayEcho: Decodable, Hashable {
    let sent: UInt32?
    let received: UInt32?
    let verified: UInt32?
    let bytes: UInt64?

    init(sent: UInt32? = 0, received: UInt32? = 0, verified: UInt32? = 0, bytes: UInt64? = 0) {
        self.sent = sent
        self.received = received
        self.verified = verified
        self.bytes = bytes
    }
}

/// One Local Play room session, as zk_room_status_json() reports it (schema 2).
/// Decoding is deliberately lenient: an unreadable document is nil (the page
/// shows "no status"), and missing optional fields fall back to neutral values.
struct LocalPlayStatus: Decodable, Hashable {
    let schema: Int
    let state: LocalPlayState
    let role: LocalPlayRole?
    let room: LocalPlayRoom?
    let address: String
    let members: [LocalPlayMember]
    let error: LocalPlayError?
    let elapsedMs: Int
    let echo: LocalPlayEcho?

    enum CodingKeys: String, CodingKey {
        case schema
        case state
        case role
        case room
        case address
        case members
        case error
        case elapsedMs
        case echo
    }

    init(schema: Int = 2,
         state: LocalPlayState = .off,
         role: LocalPlayRole? = nil,
         room: LocalPlayRoom? = nil,
         address: String = "",
         members: [LocalPlayMember] = [],
         error: LocalPlayError? = nil,
         elapsedMs: Int = 0,
         echo: LocalPlayEcho? = nil) {
        self.schema = schema
        self.state = state
        self.role = role
        self.room = room
        self.address = address
        self.members = members
        self.error = error
        self.elapsedMs = elapsedMs
        self.echo = echo
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = ((try? container.decodeIfPresent(Int.self, forKey: .schema)) ?? nil) ?? 2
        let rawState = (try? container.decodeIfPresent(String.self, forKey: .state)) ?? nil
        state = rawState.flatMap { LocalPlayState(rawValue: $0) } ?? .off
        if let rawRole = (try? container.decodeIfPresent(String.self, forKey: .role)) ?? nil {
            role = LocalPlayRole(rawValue: rawRole) ?? .none
        } else {
            role = nil
        }
        if let rawRoom = (try? container.decodeIfPresent(LocalPlayRoom.self, forKey: .room)) ?? nil {
            room = rawRoom
        } else {
            room = nil
        }
        address = ((try? container.decodeIfPresent(String.self, forKey: .address)) ?? nil) ?? ""
        if let decodedMembers = (try? container.decodeIfPresent([LocalPlayMember].self, forKey: .members)) ?? nil {
            members = decodedMembers
        } else {
            members = []
        }
        if let rawError = (try? container.decodeIfPresent(LocalPlayError.self, forKey: .error)) ?? nil {
            error = rawError
        } else {
            error = nil
        }
        elapsedMs = ((try? container.decodeIfPresent(Int.self, forKey: .elapsedMs)) ?? nil) ?? 0
        if let rawEcho = (try? container.decodeIfPresent(LocalPlayEcho.self, forKey: .echo)) ?? nil {
            echo = rawEcho
        } else {
            echo = nil
        }
    }

    // MARK: - Queries

    /// The page's neutral starting document (before the first status call).
    static let off = LocalPlayStatus()

    /// Whether the room is hosting or connected (member list and the echo
    /// test make sense only after a room exists; "joining" does not count yet).
    var isRoomUp: Bool { state == .hosting || state == .connected }

    /// Whether a room session is in progress (joining, hosting or connected):
    /// the page disables host/join and offers the leave button for all three.
    var isSessionActive: Bool { state == .joining || isRoomUp }

    /// True while a failed/room-lost card should be shown.
    var isFailed: Bool { state == .failed || state == .roomLost }

    /// The structured failure kind, nil when nothing failed.
    var failureKind: LocalPlayErrorKind? {
        guard isFailed else { return nil }
        return error?.failureKind
    }

    /// Nicknames only: the product page never shows the virtual MAC/game.
    var memberNicknames: [String] { members.map { $0.nickname } }

    /// The port to display/show for copying: the room's real port when known,
    /// else nil (caller falls back to the input field).
    var roomPort: UInt16? { room?.effectivePort }

    /// Decodes one status document; nil for malformed/unreadable JSON.
    static func decode(json: String) -> LocalPlayStatus? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LocalPlayStatus.self, from: data)
    }

    /// Decodes the C string the FFI returned; nil for a null or malformed one.
    /// zk_room_status_json() points into a thread-local buffer that is only
    /// valid until the next status call on the same thread, so it is copied
    /// with String(cString:) before anything else runs (Lead decision, M1a).
    static func decode(pointer: UnsafePointer<CChar>?) -> LocalPlayStatus? {
        guard let pointer else { return nil }
        let json = String(cString: pointer)
        guard !json.isEmpty else { return nil }
        return decode(json: json)
    }
}

// MARK: - Input parsing

/// A host:port the guest can type, and the host can copy.
struct LocalPlayEndpoint: Equatable {
    let host: String
    let port: UInt16

    var text: String { host + ":" + String(port) }
}

/// Manual address parsing for the join form: IPv4, with an optional port that
/// defaults to LocalPlayProtocol.defaultPort.
enum LocalPlayAddress {
    static func parse(_ raw: String) -> LocalPlayEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let host = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidIPv4(host) else { return nil }
        var port = LocalPlayProtocol.defaultPort
        if parts.count == 2 {
            let portText = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !portText.isEmpty,
                  portText.count <= 5,
                  portText.allSatisfy({ $0.isNumber }),
                  let parsed = UInt16(portText), parsed > 0 else { return nil }
            port = parsed
        }
        return LocalPlayEndpoint(host: host, port: port)
    }

    /// Strict dotted-quad IPv4 validation (no hostnames, no IPv6).
    static func isValidIPv4(_ text: String) -> Bool {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        for octet in octets {
            guard !octet.isEmpty, octet.count <= 3, octet.allSatisfy({ $0.isNumber }),
                  let value = Int(octet), (0...255).contains(value) else { return false }
        }
        return true
    }
}

/// Host-port field parsing: empty means "pick a free port" (C ABI port 0).
enum LocalPlayPort {
    static func parse(_ raw: String) -> UInt16? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard trimmed.count <= 5,
              trimmed.allSatisfy({ $0.isNumber }),
              let value = UInt16(trimmed) else { return nil }
        return value
    }

    /// Field text for a stored value (0 shows as the empty/automatic state).
    static func fieldText(_ value: UInt16) -> String { value == 0 ? "" : String(value) }
}

/// Room name rules: default 3ds2apple, at most 32 UTF-8 bytes, control
/// characters removed.
enum LocalPlayRoomName {
    static func normalized(_ raw: String) -> String {
        let cleaned = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? LocalPlayProtocol.defaultRoomName : cleaned
        return truncatedToUTF8Bytes(base, maximum: LocalPlayProtocol.maximumRoomNameBytes)
    }

    /// Truncates on a unicode-scalar boundary without exceeding maximum bytes.
    static func truncatedToUTF8Bytes(_ text: String, maximum: Int) -> String {
        guard maximum > 0 else { return "" }
        var result = ""
        var bytes = 0
        for scalar in text.unicodeScalars {
            let width = String(scalar).utf8.count
            guard bytes + width <= maximum else { break }
            result.unicodeScalars.append(scalar)
            bytes += width
        }
        return result
    }
}

/// Nickname rules: default is the console user name (Settings -> System), else
/// "player"; a duplicate nickname gets a 4-digit hex suffix automatically.
enum LocalPlayNickname {
    static func normalized(_ raw: String) -> String? {
        let cleaned = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func defaultNickname(consoleUsername: String?) -> String {
        normalized(consoleUsername ?? "") ?? LocalPlayProtocol.fallbackNickname
    }

    /// Adds the automatic duplicate-disambiguation suffix ("player-A1B2").
    /// The suffix is 4 upper-case hex digits; tests pass one explicitly.
    static func suffixed(_ nickname: String, suffix: String? = nil) -> String {
        let hex = suffix ?? String(format: "%04X", UInt32.random(in: 0...0xFFFF))
        return nickname + "-" + hex
    }
}
