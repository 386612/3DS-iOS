//
//  LocalPlayCoordinator.swift
//  3ds2apple
//
//  Process-level Local Play session (0.6.1 M1b): wraps the zk_room_* C ABI
//  (status JSON schema 2, ios/ZakuroBridge.h, implemented in
//  ios/zakuro-ios/src/room.rs by the M1a runtime task), polls the status every
//  0.5 s while the page is visible, detects the local network permission with a
//  read-only NWBrowser probe, and re-runs a join once with an automatic hex
//  suffix when the room rejects a duplicate nickname.
//
//  Discovery list (NetServiceBrowser/NetService advertising) is intentionally
//  not in this round: the T0 Bonjour/permission spike decides the final shape.
//  The manual IP:port path and the permission classification must work without
//  it (design section 4.7).
//
//  Threading: the coordinator is main-actor; all FFI calls happen on the main
//  queue and the Rust join happens on its own background thread. The runtime
//  status document is read-only from here.
//

import Combine
import Darwin
import Foundation
import Network
import UIKit

/// Thin wrapper around the Local Play C ABI (schema 2). Every method is
/// non-blocking except the synchronous host bind (milliseconds).
enum LocalPlayRuntime {
    /// The raw status document from the runtime, nil when there is none.
    /// zk_room_status_json() points into a thread-local buffer that the next
    /// status call on this thread reuses, so the text is copied before any
    /// other work (Lead decision, M1a).
    static func statusJSON() -> String? {
        guard let pointer = zk_room_status_json() else { return nil }
        let json = String(cString: pointer)
        return json.isEmpty ? nil : json
    }

    /// The decoded status document, nil when unreadable.
    static func status() -> LocalPlayStatus? {
        LocalPlayStatus.decode(pointer: zk_room_status_json())
    }

    /// Opens a room on this device. Returns nil on success, the FFI error text
    /// otherwise (the structured kind comes from the next status poll).
    static func host(port: UInt16, roomName: String, password: String, nickname: String) -> String? {
        roomName.withCString { roomPointer in
            password.withCString { passwordPointer in
                nickname.withCString { nicknamePointer in
                    zk_room_host(port, roomPointer, passwordPointer, nicknamePointer) == 0
                        ? nil
                        : lastError()
                }
            }
        }
    }

    /// Starts joining another device's room in the background. Returns nil once
    /// the attempt started (poll the status), the FFI error text otherwise.
    static func join(address: String, password: String, nickname: String) -> String? {
        address.withCString { addressPointer in
            password.withCString { passwordPointer in
                nickname.withCString { nicknamePointer in
                    zk_room_join(addressPointer, passwordPointer, nicknamePointer) == 0
                        ? nil
                        : lastError()
                }
            }
        }
    }

    /// Leaves the room or closes the room this device opened.
    static func leave() {
        _ = zk_room_leave()
    }

    /// Reports the title name this device is playing to the room (member list
    /// "game" field); empty clears it. The M1b product page does not load a
    /// game, so this wrapper is here for the load hook the next milestone adds.
    static func setPlaying(_ game: String) -> String? {
        game.withCString { pointer in
            zk_room_set_playing(pointer) == 0 ? nil : lastError()
        }
    }

    /// The last FFI error text on this thread; never an empty string.
    static func lastError() -> String {
        guard let pointer = zk_last_error(),
              let text = String(validatingUTF8: pointer),
              !text.isEmpty else {
            return "Unknown Local Play error"
        }
        return text
    }

    #if THREEDS2APPLE_DIAG_LOCAL_PLAY
    /// Diagnostic echo: starts one run of count messages of bytes bytes.
    static func sendEcho(count: UInt32, bytes: UInt32) -> String? {
        zk_room_echo_send(count, bytes) == 0 ? nil : lastError()
    }

    /// Diagnostic echo: drains the room mailbox into the status counters.
    static func pollEcho() {
        _ = zk_room_echo_poll()
    }
    #endif
}

/// The product page's view model: one process-wide room session plus the
/// local-network permission state and the input/status helpers the page needs.
@MainActor
final class LocalPlayCoordinator: ObservableObject {
    static let shared = LocalPlayCoordinator()

    /// Local network privacy state as inferred from the NWBrowser probe.
    enum PermissionState: Equatable {
        /// No probe result yet (or the probe could not classify the failure).
        case unknown
        case checking
        case granted
        case denied
    }

    /// A client-side failure that never reached a structured runtime status
    /// (synchronous host/join argument or bind failure, permission denial).
    struct ClientError: Equatable {
        let kind: LocalPlayErrorKind
        let detail: String?
    }

    struct HostRequest: Equatable {
        let roomName: String
        let port: UInt16
        let password: String
        let nickname: String
    }

    struct JoinRequest: Equatable {
        let address: String
        let password: String
        let nickname: String
    }

    /// The last status document (nil until the first poll).
    @Published private(set) var status: LocalPlayStatus?
    /// The raw schema-2 JSON, for the diagnostics page only.
    @Published private(set) var lastRawStatusJSON: String?
    @Published private(set) var permission: PermissionState = .unknown
    @Published private(set) var clientError: ClientError?
    @Published private(set) var localIPv4Addresses: [String] = []
    /// True while the page is visible and polling (foreground-only feature).
    @Published private(set) var isActive = false

    private var pollTimer: Timer?
    private var browser: NWBrowser?
    private var permissionTimeout: DispatchWorkItem?
    private var hostRequest: HostRequest?
    private var joinRequest: JoinRequest?
    private var didAutoSuffixNickname = false

    private init() {}

    // MARK: - Page lifecycle

    /// Called when the page appears: read the current room, probe the local
    /// network permission and start polling. Safe to call repeatedly.
    func start() {
        isActive = true
        refreshLocalAddresses()
        refresh()
        probePermission(force: false)
        startPolling()
    }

    /// Called when the page disappears or the app leaves the foreground: stop
    /// the timer and the probe. The room itself keeps running in the runtime.
    func stop() {
        isActive = false
        stopPolling()
        cancelPermissionProbe()
    }

    // MARK: - Queries the page uses

    /// The nickname default: the console user name from Settings -> System,
    /// else "player" (Lead decision Q5).
    var defaultNickname: String {
        LocalPlayNickname.defaultNickname(consoleUsername: AppSettings.shared.username)
    }

    var roomNameDefault: String { LocalPlayProtocol.defaultRoomName }

    var portFieldDefault: String { String(LocalPlayProtocol.defaultPort) }

    /// The structured error to display, nil when nothing failed.
    var activeErrorKind: LocalPlayErrorKind? {
        if let clientError { return clientError.kind }
        if let status, status.isFailed, let kind = status.failureKind { return kind }
        return nil
    }

    /// Ready-to-present error card for the page.
    var activeErrorPresentation: LocalPlayErrorPresentation? {
        if let clientError {
            return LocalPlayErrorMessage.presentation(for: clientError.kind)
        }
        if let status, status.isFailed {
            return LocalPlayErrorMessage.presentation(for: status.error)
                ?? LocalPlayErrorMessage.genericFailure
        }
        return nil
    }

    /// Whether a retry/rejoin makes sense (a host or join request was tried).
    var canRetry: Bool { hostRequest != nil || joinRequest != nil }

    /// The port the page should show/copy: the room's real port once it is up,
    /// else the configured default (the port field value is the caller's).
    var effectivePort: UInt16? { status?.roomPort }

    /// The nickname the page sends for the next host/join request.
    func nicknameForRequest(_ raw: String) -> String {
        LocalPlayNickname.normalized(raw) ?? defaultNickname
    }

    // MARK: - Actions

    /// Opens a room. The page parses/validates the port field before calling.
    func host(roomName: String, port: UInt16, password: String, nickname: String) {
        let request = HostRequest(roomName: roomName,
                                  port: port,
                                  password: password,
                                  nickname: nickname)
        hostRequest = request
        joinRequest = nil
        clientError = nil
        didAutoSuffixNickname = false
        AppLog.log("[3ds2apple] local play: opening a room (port %ld)", Int(port))
        if let errorText = LocalPlayRuntime.host(port: port,
                                                 roomName: roomName,
                                                 password: password,
                                                 nickname: nickname) {
            AppLog.log("[3ds2apple] local play: opening the room failed: %@", errorText)
            refresh()
            if status?.failureKind == nil {
                clientError = ClientError(kind: Self.synchronousFailureKind(errorText),
                                          detail: errorText)
            }
        } else {
            refresh()
        }
    }

    /// Joins a room at the already-normalized IP:port.
    func join(address: String, password: String, nickname: String) {
        let request = JoinRequest(address: address,
                                  password: password,
                                  nickname: nickname)
        joinRequest = request
        hostRequest = nil
        clientError = nil
        didAutoSuffixNickname = false
        AppLog.log("[3ds2apple] local play: joining a room")
        if let errorText = LocalPlayRuntime.join(address: address,
                                                 password: password,
                                                 nickname: nickname) {
            AppLog.log("[3ds2apple] local play: joining started but failed: %@", errorText)
            refresh()
            if status?.failureKind == nil {
                clientError = ClientError(kind: Self.synchronousFailureKind(errorText),
                                          detail: errorText)
            }
        } else {
            refresh()
        }
    }

    /// Leaves the room (or closes the hosted room). Clears the retry request.
    func leave() {
        AppLog.log("[3ds2apple] local play: leaving the room")
        LocalPlayRuntime.leave()
        hostRequest = nil
        joinRequest = nil
        clientError = nil
        didAutoSuffixNickname = false
        refresh()
    }

    /// Re-runs the last host/join request (the Retry / Rejoin button).
    func retry() {
        clientError = nil
        if let request = hostRequest {
            host(roomName: request.roomName,
                 port: request.port,
                 password: request.password,
                 nickname: request.nickname)
        } else if let request = joinRequest {
            join(address: request.address,
                 password: request.password,
                 nickname: request.nickname)
        }
        refresh()
    }

    func dismissClientError() {
        clientError = nil
    }

    /// Copies text (a room address) to the clipboard; the page shows feedback.
    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
        AppLog.log("[3ds2apple] local play: copied a room address to the clipboard")
    }

    // MARK: - Status polling

    /// Reads the runtime status once (also used by the page before the first
    /// timer tick and by the diagnostics extras).
    func refresh() {
        let raw = LocalPlayRuntime.statusJSON()
        lastRawStatusJSON = raw
        if let raw, let decoded = LocalPlayStatus.decode(json: raw) {
            apply(decoded)
        }
        if localIPv4Addresses.isEmpty {
            refreshLocalAddresses()
        }
    }

    private func apply(_ newStatus: LocalPlayStatus) {
        let previous = status
        status = newStatus
        if let previous, previous.isRoomUp, newStatus.state == .roomLost {
            AppLog.log("[3ds2apple] local play: the room was lost")
        }
        handleDuplicateNicknameIfNeeded(newStatus)
    }

    /// Q5: a duplicate nickname gets a 4-digit hex suffix; retry the join once
    /// automatically, then let the error card suggest editing the nickname.
    private func handleDuplicateNicknameIfNeeded(_ newStatus: LocalPlayStatus) {
        guard newStatus.state == .failed,
              newStatus.failureKind == .refusedNickname,
              let request = joinRequest,
              !didAutoSuffixNickname else { return }
        didAutoSuffixNickname = true
        let retryNickname = LocalPlayNickname.suffixed(request.nickname)
        joinRequest = JoinRequest(address: request.address,
                                  password: request.password,
                                  nickname: retryNickname)
        AppLog.log("[3ds2apple] local play: nickname already in the room; retrying with a hex suffix")
        _ = LocalPlayRuntime.join(address: request.address,
                                  password: request.password,
                                  nickname: retryNickname)
    }

    private func startPolling() {
        stopPolling()
        let timer = Timer(timeInterval: LocalPlayProtocol.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private static func synchronousFailureKind(_ errorText: String) -> LocalPlayErrorKind {
        let lower = errorText.lowercased()
        if lower.contains("already in use") || lower.contains("address in use")
            || lower.contains("eaddrinuse") {
            return .portInUse
        }
        if lower.contains("permission") || lower.contains("not permitted")
            || lower.contains("denied") {
            return .permissionDenied
        }
        if lower.contains("invalid") || lower.contains("address") {
            return .badAddress
        }
        return .internalError
    }

    // MARK: - Local network permission probe (design section 3.4)

    /// Probes the local network permission with a read-only NWBrowser for the
    /// app's Bonjour service type. Ready = granted; a DNS-SD policy/no-auth
    /// failure = denied; no callback within 3 s = unknown (the page then shows
    /// the explanation and keeps the manual path available).
    func probePermission(force: Bool = false) {
        guard force || (permission != .granted && permission != .checking) else { return }
        cancelPermissionProbe()
        permission = .checking
        AppLog.log("[3ds2apple] local play: probing the local network permission")

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: LocalPlayProtocol.bonjourServiceType, domain: "local."),
                                using: parameters)
        self.browser = browser

        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.permission == .checking else { return }
                self.permission = .unknown
                self.cancelPermissionProbe()
                AppLog.log("[3ds2apple] local play: permission probe timed out")
            }
        }
        permissionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + LocalPlayProtocol.permissionProbeTimeout,
                                      execute: timeout)

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleBrowserState(state)
            }
        }
        browser.start(queue: .main)
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        guard browser != nil, permission == .checking else { return }
        switch state {
        case .ready:
            permissionTimeout?.cancel()
            permissionTimeout = nil
            permission = .granted
            AppLog.log("[3ds2apple] local play: local network permission granted")
            cancelPermissionProbe()
        case .failed(let error):
            permissionTimeout?.cancel()
            permissionTimeout = nil
            let denied = Self.isPermissionDeniedError(error)
            permission = denied ? .denied : .unknown
            AppLog.log("[3ds2apple] local play: permission probe failed%@: %@",
                       denied ? " (denied)" : "",
                       String(describing: error))
            cancelPermissionProbe()
        case .cancelled:
            break
        default:
            break
        }
    }

    private func cancelPermissionProbe() {
        permissionTimeout?.cancel()
        permissionTimeout = nil
        browser?.cancel()
        browser = nil
    }

    private static func isPermissionDeniedError(_ error: NWError) -> Bool {
        let text = String(describing: error).lowercased()
        return text.contains("denied")
            || text.contains("policy")
            || text.contains("not permitted")
            || text.contains("no auth")
            || text.contains("noauth")
    }

    // MARK: - LAN IPv4 addresses (for the manual IP:port path)

    /// Re-reads this device's LAN IPv4 addresses (Wi-Fi, hotspot, Ethernet).
    /// Loopback and IPv6 are left out: a second device cannot reach them.
    func refreshLocalAddresses() {
        localIPv4Addresses = Self.localIPv4Addresses()
    }

    private static func localIPv4Addresses() -> [String] {
        var addresses: [String] = []
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = pointer {
            let entry = interface.pointee
            if let address = entry.ifa_addr,
               entry.ifa_flags & UInt32(IFF_UP) != 0,
               entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
               address.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(address,
                                         socklen_t(address.pointee.sa_len),
                                         &host,
                                         socklen_t(host.count),
                                         nil,
                                         0,
                                         NI_NUMERICHOST)
                if result == 0 {
                    let text = String(cString: host)
                    if !text.isEmpty && !addresses.contains(text) {
                        addresses.append(text)
                    }
                }
            }
            pointer = entry.ifa_next
        }
        return addresses.sorted()
    }
}
