//
//  LocalPlayErrorMessage.swift
//  3ds2apple
//
//  Localized copy for the structured Local Play error kinds (status JSON schema
//  2). The page never shows the Rust error text: zk_room_status_json() carries a
//  machine-readable kind and a free-text message for the log/diagnostics, and
//  this file maps the kind to a title, an explanation and an actionable
//  suggestion (permission path, AP isolation/hotspot advice, version mismatch,
//  password, port, room lost).
//
//  Foundation only so ios/app/Tests/LocalPlayTests can assert every kind has
//  copy; no UIKit/SwiftUI here.
//

import Foundation

/// One ready-to-present error card.
struct LocalPlayErrorPresentation: Equatable {
    /// Short card title, e.g. "Cannot reach the other device".
    let title: String
    /// One concise explanation of what happened.
    let message: String
    /// Optional next step the user can act on (settings path, hotspot advice).
    let suggestion: String?
    /// Whether the page should offer its Retry button for this kind.
    let canRetry: Bool
    /// Whether the suggestion points at the system local-network permission
    /// (the page then also offers the app-settings shortcut).
    let showsSettingsShortcut: Bool
}

/// Kind -> localized copy. The "none" placeholder has no presentation.
enum LocalPlayErrorMessage {
    /// Copy used when a request failed without a structured kind (defensive;
    /// the runtime should always send one).
    static let genericFailure = LocalPlayErrorPresentation(
        title: L10n.tr("Local Play could not start"),
        message: L10n.tr("The room request failed."),
        suggestion: L10n.tr("Try again. If it keeps failing, check the local network permission and that both devices are on the same Wi-Fi or hotspot."),
        canRetry: true,
        showsSettingsShortcut: true
    )

    /// The presentation for a failure kind, nil for .none.
    static func presentation(for kind: LocalPlayErrorKind) -> LocalPlayErrorPresentation? {
        switch kind {
        case .none:
            return nil
        case .permissionDenied:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Local network access is off"),
                message: L10n.tr("3ds2apple cannot find or join a room without local network access."),
                suggestion: L10n.tr("Open Settings → Privacy & Security → Local Network and allow 3ds2apple. The manual IP:port path needs the same permission."),
                canRetry: true,
                showsSettingsShortcut: true
            )
        case .unreachable:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Cannot reach the other device"),
                message: L10n.tr("There is no route to the other device. The local network permission may be off, the devices may be on different networks, or the router may isolate them."),
                suggestion: L10n.tr("Check Settings → Privacy & Security → Local Network and allow 3ds2apple. Use the same Wi-Fi or hotspot; if the router isolates clients, let one device open a personal hotspot and join it from the other."),
                canRetry: true,
                showsSettingsShortcut: true
            )
        case .timeout:
            return LocalPlayErrorPresentation(
                title: L10n.tr("The room did not answer"),
                message: L10n.tr("The other device did not respond within 5 seconds."),
                suggestion: L10n.tr("Check that the host's room is still open, then try again."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .refusedVersion:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Different app versions"),
                message: L10n.tr("The room was opened by another version of 3ds2apple."),
                suggestion: L10n.tr("Update both devices to the same 3ds2apple version, then try again."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .refusedPassword:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Wrong room password"),
                message: L10n.tr("The room's password does not match."),
                suggestion: L10n.tr("Type the password the host set, or join a room without a password."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .refusedFull:
            return LocalPlayErrorPresentation(
                title: L10n.tr("The room is full"),
                message: L10n.tr("This room has no free member slot."),
                suggestion: L10n.tr("Ask the host to free a slot, or open your own room."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .refusedNickname:
            return LocalPlayErrorPresentation(
                title: L10n.tr("That nickname is already in the room"),
                message: L10n.tr("Someone in the room already uses this nickname."),
                suggestion: L10n.tr("Edit your nickname and try again. The app also adds a short hex suffix automatically."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .badAddress:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Address not understood"),
                message: L10n.tr("Type the host's IPv4 address and port, for example 192.168.1.11:24873."),
                suggestion: L10n.tr("Find the host's address on its Local Play page and copy it, or type it as IP:port."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .portInUse:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Port already in use"),
                message: L10n.tr("Another app or a previous room is using this port on this device."),
                suggestion: L10n.tr("Leave the port empty to pick a free one automatically, or choose another port."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .roomLost:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Room disconnected"),
                message: L10n.tr("The room was closed, the host left, or it no longer exists."),
                suggestion: L10n.tr("Join again, or ask the host to reopen the room. Rooms do not reconnect automatically."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        case .internalError:
            return LocalPlayErrorPresentation(
                title: L10n.tr("Local Play ran into an unexpected problem"),
                message: L10n.tr("The room request failed for an unknown reason."),
                suggestion: L10n.tr("Try again. If it keeps failing, export the logs from Settings → Debug before retrying."),
                canRetry: true,
                showsSettingsShortcut: false
            )
        }
    }

    /// The presentation for a decoded error block, nil for .none/absent.
    static func presentation(for error: LocalPlayError?) -> LocalPlayErrorPresentation? {
        guard let kind = error?.failureKind else { return nil }
        return presentation(for: kind)
    }
}

// MARK: - Local network permission copy (0.6.1 task-31)

/// The local network privacy state the product page shows. The default is
/// unknown: on iOS 26 Wi-Fi a ready NWBrowser is NOT evidence of access (T0
/// evidence: the page claimed "allowed" before the user tapped Allow), so only
/// positive evidence (self-advertise + self-browse finding the app's own
/// service, or a real room opening/connecting) may switch to granted.
enum LocalPlayPermissionState: Equatable {
    case checking
    case granted
    case denied
    case unknown
}

/// One ready-to-present local network permission card.
struct LocalPlayPermissionPresentation: Equatable {
    /// Short card title (or the inline "checking" row text).
    let title: String
    /// One concise explanation of the state.
    let message: String
    /// Optional next step (settings path, manual-path reminder).
    let suggestion: String?
    /// Whether the page offers the system-settings shortcut.
    let showsSettingsShortcut: Bool
    /// Whether the page offers the "Check again" probe.
    let canRecheck: Bool
    /// True only for the positively-confirmed state: the page then shows the
    /// green "allowed" row instead of an attention card.
    let isConfirmed: Bool
}

/// Permission state -> localized copy. "unknown" deliberately says the state
/// could not be proved and points at the always-available manual IP:port path,
/// instead of claiming access is allowed.
enum LocalPlayPermissionMessage {
    static func presentation(for state: LocalPlayPermissionState) -> LocalPlayPermissionPresentation {
        switch state {
        case .checking:
            return LocalPlayPermissionPresentation(
                title: L10n.tr("Checking local network access…"),
                message: L10n.tr("iOS may ask for the local network permission the first time this page is used."),
                suggestion: nil,
                showsSettingsShortcut: false,
                canRecheck: false,
                isConfirmed: false
            )
        case .granted:
            return LocalPlayPermissionPresentation(
                title: L10n.tr("Local network access is allowed."),
                message: L10n.tr("A room feature worked on this device, so the permission is confirmed."),
                suggestion: nil,
                showsSettingsShortcut: false,
                canRecheck: false,
                isConfirmed: true
            )
        case .denied:
            return LocalPlayPermissionPresentation(
                title: L10n.tr("Local network access is off"),
                message: L10n.tr("Allow 3ds2apple in Settings → Privacy & Security → Local Network, then come back."),
                suggestion: L10n.tr("Open Settings → Privacy & Security → Local Network and allow 3ds2apple. The manual IP:port path needs the same permission."),
                showsSettingsShortcut: true,
                canRecheck: true,
                isConfirmed: false
            )
        case .unknown:
            return LocalPlayPermissionPresentation(
                title: L10n.tr("Local network access is not confirmed"),
                message: L10n.tr("3ds2apple could not prove that local network access is allowed. iOS may ask for the permission the first time a room feature is used; you can try joining a room anyway."),
                suggestion: L10n.tr("If the join fails, the error card explains whether the permission or the network is the problem. The manual IP:port path is always available. To allow access, open Settings → Privacy & Security → Local Network."),
                showsSettingsShortcut: true,
                canRecheck: true,
                isConfirmed: false
            )
        }
    }
}

// MARK: - LAN address filtering (0.6.1 task-32)

/// One IPv4 interface/address pair collected from getifaddrs. Pure data so
/// ios/app/Tests/LocalPlayTests can feed synthetic interface lists into the
/// filter below (the coordinator itself needs Darwin/Network and is app-only).
struct LocalPlayLANInterface: Equatable {
    let name: String
    let address: String
}

/// Which IPv4 addresses the Local Play page may show as this device's LAN
/// address. T0 Wi-Fi evidence: the page showed the cellular address
/// 10.92.5.49 (pdp_ip0) next to the real Wi-Fi address, which a guest cannot
/// reach. Only Wi-Fi/Ethernet (`en*`) and personal-hotspot bridge (`bridge*`)
/// interfaces can carry a usable room address; cellular (pdp_ip*), tunnels/VPN
/// (utun*/ipsec*), loopback (lo*), peer-to-peer (awdl*/llw*) and any other
/// interface are filtered out.
enum LocalPlayLANAddresses {
    /// Interface-name prefixes that can carry a usable LAN IPv4 address.
    static let interfacePrefixes = ["en", "bridge"]

    /// Whether the interface name can be a LAN address for Local Play.
    static func isLANInterface(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return interfacePrefixes.contains { name.hasPrefix($0) }
    }

    /// Unique, sorted addresses from the allowed interfaces.
    static func addresses(from interfaces: [LocalPlayLANInterface]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for interface in interfaces where isLANInterface(interface.name) {
            let address = interface.address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, !seen.contains(address) else { continue }
            seen.insert(address)
            result.append(address)
        }
        return result.sorted()
    }
}

// MARK: - Host port default + busy fallback (0.6.1 task-37, internal beta)

/// The host-port policy for opening a room: the product default is 9527; when
/// the default port is busy the app tries 19527, 29527, ... (+10000, at most
/// 10 candidates, bounded by the UInt16 port range) and keeps the first port
/// that binds. A custom port typed by the user is tried once and never
/// shifted. Pure and Foundation-only so LocalPlayTests covers the rule.
enum LocalPlayPortFallback {
    /// The product default room port (user decision for the internal beta).
    static let defaultPort: UInt16 = 9527
    /// Distance between fallback candidates.
    static let step: UInt16 = 10_000
    /// Maximum number of candidates to try (the UInt16 range ends earlier).
    static let maximumAttempts = 10

    /// The ports to try, in order.
    /// - 0 (empty field): let the system pick a free port; single attempt.
    /// - the default port: 9527, 19527, 29527, ... (no integer overflow).
    /// - any custom port: exactly that port, no fallback.
    static func candidates(requestedPort: UInt16) -> [UInt16] {
        if requestedPort == 0 { return [0] }
        guard requestedPort == defaultPort else { return [requestedPort] }
        var ports: [UInt16] = []
        var port = defaultPort
        for _ in 0..<maximumAttempts {
            ports.append(port)
            let (next, overflow) = port.addingReportingOverflow(step)
            guard !overflow else { break }
            port = next
        }
        return ports
    }

    /// Whether a zk_room_host error text means the port is occupied (Rust
    /// reports "(AddrInUse)"; std maps it to "Address already in use").
    /// Only this failure advances to the next default-port candidate.
    static func isAddressInUseError(_ errorText: String) -> Bool {
        let lower = errorText.lowercased()
        return lower.contains("addrinuse")
            || lower.contains("address already in use")
            || lower.contains("address in use")
    }

    /// Parses the manual join field; when the port is omitted the product
    /// default (9527) is used (the legacy model parser keeps 24873 for its own
    /// callers outside the Local Play page).
    static func parseJoinAddress(_ raw: String) -> LocalPlayEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(":") else {
            return LocalPlayAddress.parse(trimmed)
        }
        return LocalPlayAddress.parse(trimmed + ":" + String(defaultPort))
    }

    /// The hint under the port field.
    static var hint: String {
        L10n.format(
            "The default port is %ld. If it is busy, the app tries %ld, %ld, … instead (a custom port is tried only once). Leave the port empty to let the system choose.",
            Int(defaultPort),
            Int(defaultPort) + Int(step),
            Int(defaultPort) + 2 * Int(step)
        )
    }

    /// The notice after a successful fallback.
    static func fallbackNotice(requested: UInt16, actual: UInt16) -> String {
        L10n.format("Port %ld was busy; the room uses %ld instead.", Int(requested), Int(actual))
    }
}

/// A room opened on a fallback port because the requested/default port was
/// busy. isFallback is false when the requested port bound directly.
struct LocalPlayPortFallbackNotice: Equatable {
    let requested: UInt16
    let actual: UInt16

    var isFallback: Bool { requested != actual }
}
