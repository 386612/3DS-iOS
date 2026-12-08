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
    /// Local network privacy as proved by positive evidence only; the default
    /// is unknown (a ready browser does not prove access on iOS 26 Wi-Fi).
    @Published private(set) var permission: LocalPlayPermissionState = .unknown
    /// Set when the default host port was busy and the room opened on a
    /// fallback candidate; the page then shows the actual port and the notice.
    @Published private(set) var portFallback: LocalPlayPortFallbackNotice?
    @Published private(set) var clientError: ClientError?
    @Published private(set) var localIPv4Addresses: [String] = []
    /// True while the page is visible and polling (foreground-only feature).
    @Published private(set) var isActive = false

    private var pollTimer: Timer?
    /// Self-advertise + self-browse probe: a listener advertises a uniquely
    /// named _3ds2apple._tcp service and the browser must discover that name.
    private var permissionListener: NWListener?
    private var permissionBrowser: NWBrowser?
    private var permissionProbeServiceName: String?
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
        // A probe interrupted by leaving the page must not stay "checking"
        // forever (probePermission refuses to re-run for a checking state).
        if permission == .checking {
            permission = .unknown
        }
        cancelPermissionProbe()
    }

    // MARK: - Queries the page uses

    /// The nickname default: the console user name from Settings -> System,
    /// else "player" (Lead decision Q5).
    var defaultNickname: String {
        LocalPlayNickname.defaultNickname(consoleUsername: AppSettings.shared.username)
    }

    var roomNameDefault: String { LocalPlayProtocol.defaultRoomName }

    var portFieldDefault: String { String(LocalPlayPortFallback.defaultPort) }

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
    /// The default port (9527) falls back to 19527/29527/... while the port is
    /// reported busy; a custom port is tried once. The page then shows the real
    /// port from the status document plus the fallback notice.
    func host(roomName: String, port: UInt16, password: String, nickname: String) {
        let request = HostRequest(roomName: roomName,
                                  port: port,
                                  password: password,
                                  nickname: nickname)
        hostRequest = request
        joinRequest = nil
        clientError = nil
        didAutoSuffixNickname = false
        portFallback = nil

        let candidates = LocalPlayPortFallback.candidates(requestedPort: port)
        var lastErrorText = ""
        for (index, candidate) in candidates.enumerated() {
            AppLog.log("[3ds2apple] local play: opening a room (port %ld)", Int(candidate))
            let errorText = LocalPlayRuntime.host(port: candidate,
                                                  roomName: roomName,
                                                  password: password,
                                                  nickname: nickname)
            if let errorText {
                lastErrorText = errorText
                let hasNext = index + 1 < candidates.count
                if hasNext && LocalPlayPortFallback.isAddressInUseError(errorText) {
                    AppLog.log("[3ds2apple] local play: port %ld is busy; trying the next fallback port",
                               Int(candidate))
                    continue
                }
                AppLog.log("[3ds2apple] local play: opening the room failed: %@", errorText)
                refresh()
                if status?.failureKind == nil {
                    clientError = ClientError(kind: Self.synchronousFailureKind(errorText),
                                              detail: errorText)
                }
                return
            }
            if port != 0 && candidate != port {
                portFallback = LocalPlayPortFallbackNotice(requested: port, actual: candidate)
                AppLog.log("[3ds2apple] local play: port %ld was busy; the room opened on %ld",
                           Int(port), Int(candidate))
            }
            refresh()
            return
        }
        // Only the default sequence can exhaust: every candidate was busy.
        AppLog.log("[3ds2apple] local play: every fallback port was busy")
        refresh()
        if status?.failureKind == nil {
            clientError = ClientError(kind: .portInUse, detail: lastErrorText)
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
        portFallback = nil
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
        portFallback = nil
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
        // A room can only be hosted/joined over the local network, so a real
        // room session is positive evidence that access is granted.
        if newStatus.isRoomUp {
            confirmPermissionFromRoomSuccess()
        }
        handleDuplicateNicknameIfNeeded(newStatus)
    }

    /// Positive evidence path 2: an actual room was opened or joined.
    private func confirmPermissionFromRoomSuccess() {
        guard permission != .granted else { return }
        permission = .granted
        cancelPermissionProbe()
        AppLog.log("[3ds2apple] local play: permission confirmed by a successful room session")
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

    // MARK: - Local network permission (positive evidence only; task-31)

    /// How long the self-advertise + self-browse probe may take.
    private static let permissionProbeTimeout: TimeInterval = 6

    /// Probes the local network permission with a self-advertise + self-browse
    /// round trip of the app's own Bonjour service type. On iOS 26 Wi-Fi the
    /// browser's first .ready can fire before the user allows local network
    /// access (T0 evidence), so a ready browser alone NEVER means granted.
    /// Only discovering the uniquely named service this call just advertised
    /// (or a real room opening/connecting) proves access; a DNS-SD policy or
    /// no-auth failure means denied; anything else stays unknown and the page
    /// keeps the manual IP:port path available.
    func probePermission(force: Bool = false) {
        guard force || (permission != .granted && permission != .checking) else { return }
        cancelPermissionProbe()
        permission = .checking
        let probeName = "3ds2apple-probe-" + String(UUID().uuidString.prefix(8))
        permissionProbeServiceName = probeName
        AppLog.log("[3ds2apple] local play: probing the local network permission (self-advertise + self-browse)")

        do {
            let listener = try NWListener(using: .tcp, on: .any)
            listener.service = NWListener.Service(name: probeName,
                                                  type: LocalPlayProtocol.bonjourServiceType)
            listener.newConnectionHandler = { connection in connection.cancel() }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleProbeListenerState(state)
                }
            }
            permissionListener = listener
            listener.start(queue: .main)
        } catch {
            AppLog.log("[3ds2apple] local play: permission probe listener could not start: %@",
                       String(describing: error))
            permission = .unknown
            cancelPermissionProbe()
            return
        }

        let browser = NWBrowser(for: .bonjour(type: LocalPlayProtocol.bonjourServiceType, domain: "local."),
                                using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleProbeResults(results)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleProbeBrowserState(state)
            }
        }
        permissionBrowser = browser
        browser.start(queue: .main)

        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.permission == .checking else { return }
                AppLog.log("[3ds2apple] local play: permission probe inconclusive; keeping unknown")
                self.permission = .unknown
                self.cancelPermissionProbe()
            }
        }
        permissionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.permissionProbeTimeout,
                                      execute: timeout)
    }

    /// Positive evidence: the browser found the service this probe advertised.
    private func handleProbeResults(_ results: Set<NWBrowser.Result>) {
        guard permission == .checking, let probeName = permissionProbeServiceName else { return }
        let found = results.contains { result in
            if case let .service(name, _, _, _) = result.endpoint {
                return name == probeName
            }
            return false
        }
        guard found else { return }
        AppLog.log("[3ds2apple] local play: permission confirmed (own advertised service discovered)")
        permission = .granted
        cancelPermissionProbe()
    }

    private func handleProbeListenerState(_ state: NWListener.State) {
        guard permission == .checking else { return }
        guard case .failed(let error) = state else { return }
        if Self.isPermissionDeniedError(error) {
            AppLog.log("[3ds2apple] local play: local network permission denied (advertisement): %@",
                       String(describing: error))
            permission = .denied
            cancelPermissionProbe()
        } else {
            // Advertising can fail for reasons unrelated to the permission;
            // the browser result / timeout still decides the state.
            AppLog.log("[3ds2apple] local play: probe advertisement failed: %@",
                       String(describing: error))
        }
    }

    private func handleProbeBrowserState(_ state: NWBrowser.State) {
        guard permission == .checking, permissionBrowser != nil else { return }
        switch state {
        case .ready:
            // NOT evidence of access (see probePermission): wait for our own
            // advertised service to show up in browseResults or the timeout.
            break
        case .failed(let error):
            let denied = Self.isPermissionDeniedError(error)
            permission = denied ? .denied : .unknown
            AppLog.log("[3ds2apple] local play: permission probe browser failed%@: %@",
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
        permissionBrowser?.cancel()
        permissionBrowser = nil
        permissionListener?.cancel()
        permissionListener = nil
        permissionProbeServiceName = nil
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

    /// Re-reads this device's LAN IPv4 addresses: only Wi-Fi/Ethernet (en*) and
    /// personal-hotspot bridge (bridge*) interfaces count. Cellular, tunnel,
    /// loopback and peer-to-peer interfaces are filtered out because a guest
    /// cannot reach them as a room address (T0: the page showed the cellular
    /// 10.92.5.49 next to the real Wi-Fi address).
    func refreshLocalAddresses() {
        localIPv4Addresses = Self.localIPv4Addresses()
    }

    private static func localIPv4Addresses() -> [String] {
        var interfaces: [LocalPlayLANInterface] = []
        var rawInterfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&rawInterfaces) == 0, let first = rawInterfaces else { return [] }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = pointer {
            let entry = interface.pointee
            if let address = entry.ifa_addr,
               let name = entry.ifa_name,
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
                    interfaces.append(LocalPlayLANInterface(name: String(cString: name),
                                                            address: String(cString: host)))
                }
            }
            pointer = entry.ifa_next
        }
        // Pure filter (host-testable in LocalPlayTests): en*/bridge* only.
        let lanAddresses = LocalPlayLANAddresses.addresses(from: interfaces)
        let ignored = interfaces.count - lanAddresses.count
        if ignored > 0 {
            AppLog.log(
                "[3ds2apple] local play: ignoring %ld non-LAN IPv4 interface address(es) (cellular/tunnel/loopback)",
                ignored
            )
        }
        return lanAddresses
    }
}
