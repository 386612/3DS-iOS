//
//  LocalPlayP2PSpike.swift
//  3ds2apple
//
//  Diagnostic-only M0 spike (task-34): Network.framework Apple peer-to-peer
//  Wi-Fi (NWParameters.includePeerToPeer) discovery + a loopback TCP relay onto
//  the existing Rust room. This file is compiled only with
//  THREEDS2APPLE_DIAG_LOCAL_PLAY; the product shell has no reference to it.
//
//  What the page proves on two real devices:
//    - NWBrowser/NWListener discover each other with includePeerToPeer even
//      when the Wi-Fi is isolated (no A<->B TCP);
//    - a raw 100 x 1 KiB echo over the P2P connection works;
//    - the P2P stream can carry the unmodified room TCP protocol: the host
//      relay dials 127.0.0.1:<roomPort>, the guest relay listens on
//      127.0.0.1:<ephemeral> and calls the normal zk_room_join. The room then
//      reports hosting/connected and members like any LAN room.
//
//  The product zero-trace contract: this whole file is inside the #if, the
//  diagnostic page link is in LocalPlayDiagnosticsExtras.swift (also #if), and
//  scripts/build-ios-app.sh adds NSBonjourServices _3ds2apple-p2p._tcp only to
//  the diagnostic .app Info.plist. The product project.yml is untouched.
//
//  Threading: the coordinator is @MainActor (matches the product coordinator);
//  Network.framework objects run on a private queue, the two relay byte pumps
//  use blocking loopback sockets on their own queues, and every UI update is
//  dispatched back to the main queue. The Rust room join stays on the runtime's
//  own background thread (zk_room_join).
//

#if THREEDS2APPLE_DIAG_LOCAL_PLAY

import Combine
import Darwin
import Dispatch
import Foundation
import Network
import SwiftUI

// MARK: - Protocol constants

enum LocalPlayP2PSpikeProtocol {
    /// Separate Bonjour type from the LAN room type; declared in the
    /// diagnostic Info.plist only (build script PlistBuddy injection).
    static let serviceType = "_3ds2apple-p2p._tcp"
    static let serviceDomain = "local."
    static let instanceSuffix = " · "
    static let connectTimeout: TimeInterval = 10
    /// iOS 26 needs a short settle window after the browse result before the
    /// peer-to-peer NWConnection can reach .ready (T0 evidence, task-38).
    static let settleDelay: TimeInterval = 0.8
    /// Delay before the one retry of a failed/timed-out attempt.
    static let retryDelay: TimeInterval = 0.5
    static let maxConnectAttempts = 2
    static let echoCount: UInt32 = 100
    static let echoBytes: Int = 1024
    static let maximumLabelBytes = 63
}

enum LocalPlayP2PSpikeMode: String, CaseIterable, Identifiable {
    case echo
    case relay

    var id: String { rawValue }
    var title: String { self == .echo ? "Raw echo" : "Room relay" }
}

enum LocalPlayP2PSpikeState: Equatable {
    case idle
    case advertising
    case browsing
    case connecting
    case connected
    case relaying
    case failed(String)

    var text: String {
        switch self {
        case .idle: return "idle"
        case .advertising: return "advertising"
        case .browsing: return "browsing"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .relaying: return "relaying"
        case .failed(let message): return "failed: " + message
        }
    }
}

enum LocalPlayP2PSpikeError: LocalizedError {
    case listener(String)
    case browser(String)
    case loopback(String)
    case connection(String)
    case timeout
    case relay(String)
    case echo(String)

    var errorDescription: String? {
        switch self {
        case .listener(let text): return "P2P listener: " + text
        case .browser(let text): return "P2P browser: " + text
        case .loopback(let text): return "Loopback relay: " + text
        case .connection(let text): return "P2P connection: " + text
        case .timeout: return "P2P connection timed out"
        case .relay(let text): return "P2P relay: " + text
        case .echo(let text): return "P2P echo: " + text
        }
    }
}

// MARK: - Peer list model

struct LocalPlayP2PSpikePeer: Identifiable, Equatable {
    let name: String
    let details: String
    let endpoint: NWEndpoint
    /// The Bonjour endpoint parts, kept so a connection can be retried with a
    /// clean service endpoint (the original one may be pinned to en0, which is
    /// exactly the AP-isolated LAN path that fails).
    let serviceName: String
    let serviceType: String
    let serviceDomain: String
    /// The interfaces on which the browser discovered the service. AWDL shows
    /// up as an interface named "awdl0"; it is the path that does not depend on
    /// the router forwarding client traffic.
    let interfaces: [NWInterface]

    var id: String { name + "|" + details }

    static func == (lhs: LocalPlayP2PSpikePeer, rhs: LocalPlayP2PSpikePeer) -> Bool {
        lhs.id == rhs.id
    }

    /// The AWDL interface if the browse result included it.
    var awdlInterface: NWInterface? {
        interfaces.first { $0.name == "awdl0" }
    }

    var interfaceSummary: String {
        interfaces.map { $0.name + "[" + LocalPlayP2PSpikePeer.typeName($0.type) + "]" }.joined(separator: ", ")
    }

    static func typeName(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wiredEthernet: return "ethernet"
        case .loopback: return "loopback"
        default: return "other"
        }
    }
}

// MARK: - Diagnostic coordinator

@MainActor
final class LocalPlayP2PSpikeCoordinator: ObservableObject {
    @Published private(set) var state: LocalPlayP2PSpikeState = .idle
    @Published private(set) var peers: [LocalPlayP2PSpikePeer] = []
    @Published private(set) var notes: [String] = []
    @Published private(set) var echoSent: UInt32 = 0
    @Published private(set) var echoReceived: UInt32 = 0
    @Published private(set) var echoVerified: UInt32 = 0
    @Published private(set) var echoBytes: UInt64 = 0
    @Published private(set) var relayNote: String = ""
    /// Auto-run diagnostics (task-38): how many P2P peers the listener accepted
    /// and the advertised Bonjour name, so a headless host can report result.
    @Published private(set) var acceptedPeerCount = 0
    @Published private(set) var advertisedName = ""
    @Published private(set) var currentAttempt = 0

    private let networkQueue = DispatchQueue(label: "3ds2apple.p2p.network")
    private let relayQueue = DispatchQueue(label: "3ds2apple.p2p.relay")

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var echoSession: LocalPlayP2PEchoSession?
    private var relayPipe: LocalPlayP2PRelayPipe?
    private var loopbackServer: LocalPlayP2PLoopbackServer?
    private var connectTimeout: DispatchWorkItem?
    private var mode: LocalPlayP2PSpikeMode = .echo
    private var roomPort: UInt16?
    private var onLoopbackPort: ((UInt16) -> Void)?
    private var isHost = false
    /// The peer/attempt state for the current "Connect" press. The browser is
    /// deliberately kept alive until the connection is ready or all attempts
    /// fail: iOS 26 needs it for the peer-to-peer resolution path.
    private var pendingPeer: LocalPlayP2PSpikePeer?
    private var pendingOnLoopbackPort: ((UInt16) -> Void)?
    private var sessionGeneration = 0
    private var attemptGeneration = 0
    private var connectAttempt = 0
    private var retryScheduled = false
    /// Observes the app's paths while browsing, mostly to log whether awdl0 is
    /// visible (the browse result's interfaces are the primary source, this is
    /// a fallback for pinning the connection).
    private var pathMonitor: NWPathMonitor?
    private var monitoredAWDL: NWInterface?

    // MARK: - Logging

    func note(_ text: String) {
        let line = "[" + Self.timestamp() + "] " + text
        notes.append(line)
        if notes.count > 120 { notes.removeFirst(notes.count - 120) }
        AppLog.log("[3ds2apple] P2P spike: %@", text)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }

    // MARK: - Host advertising

    func startAdvertising(mode: LocalPlayP2PSpikeMode,
                          roomPort: UInt16?,
                          roomName: String,
                          passwordRequired: Bool,
                          nickname: String) {
        stop()
        self.mode = mode
        self.roomPort = roomPort
        self.isHost = true
        self.acceptedPeerCount = 0
        self.currentAttempt = 0
        self.relayNote = mode == .relay ? "host relay -> 127.0.0.1:" + String(roomPort ?? 0) : "raw echo responder"

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        do {
            let listener = try NWListener(using: parameters, on: .any)
            let name = Self.serviceInstanceName(roomName: roomName, nickname: nickname)
            let txt = Self.txtRecord(roomName: roomName, passwordRequired: passwordRequired)
            listener.service = NWListener.Service(name: name,
                                                  type: LocalPlayP2PSpikeProtocol.serviceType,
                                                  domain: LocalPlayP2PSpikeProtocol.serviceDomain,
                                                  txtRecord: txt)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.accept(connection)
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleListenerState(state)
                }
            }
            listener.serviceRegistrationUpdateHandler = { [weak self] change in
                Task { @MainActor [weak self] in
                    self?.note("service registration change: " + String(describing: change))
                }
            }
            self.listener = listener
            self.advertisedName = name
            self.state = .advertising
            note("advertising " + LocalPlayP2PSpikeProtocol.serviceType + " as " + name
                 + " params=[" + Self.parametersSummary(parameters) + "]")
            listener.start(queue: networkQueue)
        } catch {
            fail("listener could not start: " + String(describing: error))
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            self.state = .advertising
            note("listener ready on " + String(describing: listener?.port)
                 + " (service " + LocalPlayP2PSpikeProtocol.serviceType + "); waiting for a nearby device")
        case .failed(let error):
            fail("listener failed: " + String(describing: error))
        case .waiting(let error):
            note("listener waiting: " + String(describing: error))
        case .cancelled:
            note("listener cancelled")
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.note("accepted connection state=" + Self.connectionStateText(state)
                           + " " + Self.pathSummary(connection.currentPath))
            }
        }
        note("accepted endpoint=" + String(describing: connection.endpoint)
             + " " + Self.pathSummary(connection.currentPath))
        acceptedPeerCount += 1
        switch mode {
        case .echo:
            note("accepted a P2P peer (raw echo responder)")
            self.state = .connected
            startEchoSession(connection: connection, initiator: false)
        case .relay:
            guard let roomPort else {
                note("relay connection accepted but no room port is known")
                connection.cancel()
                return
            }
            note("accepted a P2P peer; dialing room server on 127.0.0.1:" + String(roomPort))
            relayQueue.async { [weak self] in
                do {
                    let fd = try LocalPlayP2PLoopback.connect(port: roomPort)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.attachRelay(connection: connection, fd: fd)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self?.note("loopback dial to the room server failed: " + String(describing: error))
                        connection.cancel()
                    }
                }
            }
        }
    }

    // MARK: - Guest browsing / connecting

    func startBrowsing() {
        stop()
        isHost = false
        mode = .echo
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: LocalPlayP2PSpikeProtocol.serviceType,
                                             domain: LocalPlayP2PSpikeProtocol.serviceDomain),
                                using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, changes in
            Task { @MainActor [weak self] in
                self?.handleBrowseResults(results, changes)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleBrowserState(state)
            }
        }
        self.browser = browser
        self.state = .browsing
        note("browsing " + LocalPlayP2PSpikeProtocol.serviceType + " over peer-to-peer Wi-Fi params=["
             + Self.parametersSummary(parameters) + "]")
        startPathMonitor()
        browser.start(queue: networkQueue)
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            note("browser ready")
        case .failed(let error):
            fail("browser failed: " + String(describing: error))
        case .waiting(let error):
            note("browser waiting: " + String(describing: error))
        case .cancelled:
            note("browser cancelled")
        default:
            break
        }
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>,
                                     _ changes: Set<NWBrowser.Result.Change>) {
        note("browse update: results=" + String(results.count) + " changes=" + String(changes.count))
        var found: [LocalPlayP2PSpikePeer] = []
        for result in results {
            switch result.endpoint {
            case let .service(name, type, domain, interface):
                let ifaces = result.interfaces.map {
                    $0.name + "[" + LocalPlayP2PSpikePeer.typeName($0.type) + "]"
                }.joined(separator: ", ")
                let details = type + "." + domain
                    + " ifaces=[" + ifaces + "]"
                    + (interface == nil ? "" : " endpoint-iface=" + interface!.name)
                note("peer " + name + " " + details)
                found.append(LocalPlayP2PSpikePeer(name: name,
                                                   details: details,
                                                   endpoint: result.endpoint,
                                                   serviceName: name,
                                                   serviceType: type,
                                                   serviceDomain: domain,
                                                   interfaces: result.interfaces))
            default:
                note("browse result is not a service: " + String(describing: result.endpoint))
            }
        }
        peers = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func connect(to peer: LocalPlayP2PSpikePeer,
                 mode: LocalPlayP2PSpikeMode,
                 onLoopbackPort: ((UInt16) -> Void)? = nil) {
        // Keep the browser alive through the settle window and the retry: the
        // iOS 26 peer-to-peer browsing path sometimes needs the browse to stay
        // up while the NWConnection is preparing (T0 task-38).
        connectTimeout?.cancel()
        connectTimeout = nil
        connection?.cancel()
        connection = nil
        echoSession?.stop()
        echoSession = nil
        relayPipe?.close()
        relayPipe = nil
        loopbackServer?.stop()
        loopbackServer = nil
        sessionGeneration += 1
        attemptGeneration += 1
        retryScheduled = false
        let session = sessionGeneration
        pendingPeer = peer
        pendingOnLoopbackPort = onLoopbackPort
        self.mode = mode
        self.isHost = false
        self.onLoopbackPort = nil
        self.relayNote = ""
        self.connectAttempt = 0
        self.currentAttempt = 0
        self.acceptedPeerCount = 0
        self.state = .connecting
        note("selected " + peer.name + " ifaces=[" + peer.interfaceSummary + "]"
             + " awdl0=" + (peer.awdlInterface == nil ? "no" : "yes")
             + "; settling " + String(LocalPlayP2PSpikeProtocol.settleDelay)
             + " s before NWConnection, browser stays up")
        DispatchQueue.main.asyncAfter(deadline: .now() + LocalPlayP2PSpikeProtocol.settleDelay) { [weak self] in
            self?.beginConnectionAttempt(session: session)
        }
    }

    private func beginConnectionAttempt(session: Int) {
        guard session == sessionGeneration, let peer = pendingPeer else { return }
        retryScheduled = false
        connectAttempt += 1
        attemptGeneration += 1
        let attempt = connectAttempt
        currentAttempt = attempt
        let generation = attemptGeneration
        let plan = connectionPlan(for: peer, attempt: attempt)
        note("connection attempt #" + String(attempt) + ": " + plan.reason
             + " endpoint=" + String(describing: plan.endpoint)
             + " params=[" + Self.parametersSummary(plan.parameters) + "]")
        let connection = NWConnection(to: plan.endpoint, using: plan.parameters)
        self.connection = connection
        state = .connecting
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self,
                      self.sessionGeneration == session,
                      self.attemptGeneration == generation else { return }
                self.handleConnectionState(state, attempt: attempt)
            }
        }
        connection.start(queue: networkQueue)
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.sessionGeneration == session,
                      self.attemptGeneration == generation else { return }
                self.note("attempt #" + String(attempt) + " still "
                          + Self.connectionStateText(connection.state) + " after "
                          + String(Int(LocalPlayP2PSpikeProtocol.connectTimeout)) + " s; "
                          + Self.pathSummary(connection.currentPath))
                self.retryOrFail("timed out", session: session)
            }
        }
        connectTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + LocalPlayP2PSpikeProtocol.connectTimeout,
                                      execute: timeout)
    }

    private func connectionPlan(for peer: LocalPlayP2PSpikePeer,
                                attempt: Int) -> (parameters: NWParameters,
                                                    endpoint: NWEndpoint,
                                                    reason: String) {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let awdlInterface = peer.awdlInterface ?? monitoredAWDL
        switch attempt {
        case 1:
            if let awdl = awdlInterface {
                parameters.requiredInterface = awdl
                let endpoint = NWEndpoint.service(name: peer.serviceName,
                                                  type: peer.serviceType,
                                                  domain: peer.serviceDomain,
                                                  interface: awdl)
                return (parameters, endpoint, "service endpoint pinned to awdl0")
            }
            let endpoint = NWEndpoint.service(name: peer.serviceName,
                                              type: peer.serviceType,
                                              domain: peer.serviceDomain,
                                              interface: nil)
            return (parameters, endpoint, "service endpoint without an interface (awdl0 not in browse result)")
        default:
            if let awdl = awdlInterface {
                parameters.requiredInterface = awdl
                return (parameters, peer.endpoint, "original endpoint pinned to awdl0")
            }
            return (parameters, peer.endpoint, "original endpoint, default interface selection")
        }
    }

    private func retryOrFail(_ message: String, session: Int) {
        guard session == sessionGeneration, !retryScheduled else { return }
        retryScheduled = true
        connectTimeout?.cancel()
        connectTimeout = nil
        connection?.cancel()
        connection = nil
        // Invalidate the current attempt before scheduling the retry, so a
        // late .ready/.failed from the cancelled connection cannot be applied.
        attemptGeneration += 1
        if connectAttempt < LocalPlayP2PSpikeProtocol.maxConnectAttempts {
            note("attempt #" + String(connectAttempt) + " did not connect (" + message
                 + "); retrying in " + String(LocalPlayP2PSpikeProtocol.retryDelay)
                 + " s, browser still running")
            state = .connecting
            DispatchQueue.main.asyncAfter(deadline: .now() + LocalPlayP2PSpikeProtocol.retryDelay) { [weak self] in
                self?.beginConnectionAttempt(session: session)
            }
        } else {
            fail("connection failed after " + String(connectAttempt) + " attempts: " + message)
        }
    }

    private func handleConnectionState(_ state: NWConnection.State, attempt: Int) {
        note("connection #" + String(attempt) + " state=" + Self.connectionStateText(state)
             + " " + Self.pathSummary(connection?.currentPath))
        switch state {
        case .ready:
            connectTimeout?.cancel()
            connectTimeout = nil
            note("P2P connection ready after attempt #" + String(attempt)
                 + "; stopping the browser now")
            browser?.cancel()
            browser = nil
            if mode == .echo {
                self.state = .connected
                if let connection { startEchoSession(connection: connection, initiator: true) }
            } else {
                onLoopbackPort = pendingOnLoopbackPort
                beginGuestRelay()
            }
        case .failed(let error):
            retryOrFail("failed: " + String(describing: error), session: sessionGeneration)
        case .waiting(let error):
            note("connection waiting: " + String(describing: error)
                 + "; the framework keeps retrying until our "
                 + String(Int(LocalPlayP2PSpikeProtocol.connectTimeout)) + " s deadline")
        case .cancelled:
            note("connection cancelled")
        default:
            break
        }
    }

    private func beginGuestRelay() {
        do {
            let server = try LocalPlayP2PLoopbackServer { [weak self] fd in
                DispatchQueue.main.async {
                    guard let self, let connection = self.connection else {
                        Darwin.close(fd)
                        return
                    }
                    self.attachRelay(connection: connection, fd: fd)
                }
            }
            let port = try server.start()
            loopbackServer = server
            relayNote = "guest relay 127.0.0.1:" + String(port) + " -> P2P"
            note("guest loopback relay listening on 127.0.0.1:" + String(port))
            state = .relaying
            onLoopbackPort?(port)
        } catch {
            fail("guest loopback listener failed: " + String(describing: error))
        }
    }

    private func attachRelay(connection: NWConnection, fd: Int32) {
        let pipe = LocalPlayP2PRelayPipe(connection: connection, fd: fd) { [weak self] in
            DispatchQueue.main.async {
                self?.note("relay closed")
                if self?.state == .relaying { self?.state = .idle }
            }
        }
        relayPipe = pipe
        state = .relaying
        pipe.start()
        note("relay running: P2P <-> loopback TCP")
    }

    // MARK: - Raw echo

    private func startEchoSession(connection: NWConnection, initiator: Bool) {
        echoSent = 0
        echoReceived = 0
        echoVerified = 0
        echoBytes = 0
        let session = LocalPlayP2PEchoSession(connection: connection,
                                              initiator: initiator,
                                              queue: relayQueue)
        session.onProgress = { [weak self] sent, received, verified, bytes in
            DispatchQueue.main.async {
                self?.echoSent = sent
                self?.echoReceived = received
                self?.echoVerified = verified
                self?.echoBytes = bytes
            }
        }
        session.onError = { [weak self] text in
            DispatchQueue.main.async { self?.note("echo: " + text) }
        }
        echoSession = session
        session.start()
        note(initiator ? "raw echo initiator ready" : "raw echo responder ready")
    }

    func runEcho(count: UInt32 = LocalPlayP2PSpikeProtocol.echoCount,
                 bytes: Int = LocalPlayP2PSpikeProtocol.echoBytes) {
        guard let echoSession else {
            note("run echo: no echo connection")
            return
        }
        echoSession.sendBurst(count: count, bytes: bytes)
        note("sent " + String(count) + " x " + String(bytes) + " B echo request")
    }

    // MARK: - Stop

    func stop() {
        sessionGeneration += 1
        attemptGeneration += 1
        retryScheduled = false
        pendingPeer = nil
        pendingOnLoopbackPort = nil
        connectAttempt = 0
        connectTimeout?.cancel()
        connectTimeout = nil
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        monitoredAWDL = nil
        connection?.cancel()
        connection = nil
        echoSession?.stop()
        echoSession = nil
        relayPipe?.close()
        relayPipe = nil
        loopbackServer?.stop()
        loopbackServer = nil
        onLoopbackPort = nil
        state = .idle
        peers = []
        relayNote = ""
        acceptedPeerCount = 0
        advertisedName = ""
        currentAttempt = 0
        note("stopped")
    }

    private func fail(_ message: String) {
        note("error: " + message)
        sessionGeneration += 1
        attemptGeneration += 1
        retryScheduled = false
        pendingPeer = nil
        pendingOnLoopbackPort = nil
        connectTimeout?.cancel()
        connectTimeout = nil
        state = .failed(message)
        acceptedPeerCount = 0
        advertisedName = ""
        currentAttempt = 0
        listener?.cancel()
        browser?.cancel()
        browser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        monitoredAWDL = nil
        connection?.cancel()
        connection = nil
        echoSession?.stop()
        echoSession = nil
        relayPipe?.close()
        relayPipe = nil
        loopbackServer?.stop()
        loopbackServer = nil
    }

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.note("path monitor: " + Self.pathSummary(path))
                if let awdl = path.availableInterfaces.first(where: { $0.name == "awdl0" }) {
                    self.monitoredAWDL = awdl
                    self.note("path monitor: recorded awdl0 for connection pinning")
                }
            }
        }
        pathMonitor = monitor
        monitor.start(queue: networkQueue)
        note("path monitor started")
    }

    // MARK: - Diagnostics helpers

    private static func connectionStateText(_ state: NWConnection.State) -> String {
        switch state {
        case .setup: return "setup"
        case .preparing: return "preparing"
        case .waiting(let error): return "waiting(" + String(describing: error) + ")"
        case .ready: return "ready"
        case .failed(let error): return "failed(" + String(describing: error) + ")"
        case .cancelled: return "cancelled"
        default: return "unknown"
        }
    }

    private static func pathSummary(_ path: NWPath?) -> String {
        guard let path else { return "path=nil" }
        let interfaces = path.availableInterfaces.map {
            $0.name + "[" + LocalPlayP2PSpikePeer.typeName($0.type) + "]"
        }.joined(separator: ",")
        return "path status=" + String(describing: path.status)
            + " wifi=" + String(path.usesInterfaceType(.wifi))
            + " ifaces=[" + interfaces + "]"
            + " local=" + String(describing: path.localEndpoint)
            + " remote=" + String(describing: path.remoteEndpoint)
    }

    private static func parametersSummary(_ parameters: NWParameters) -> String {
        var text = "includePeerToPeer=" + String(parameters.includePeerToPeer)
        if let interface = parameters.requiredInterface {
            text += " requiredInterface=" + interface.name
                + "[" + LocalPlayP2PSpikePeer.typeName(interface.type) + "]"
        }
        if let prohibited = parameters.prohibitedInterfaces, !prohibited.isEmpty {
            text += " prohibitedInterfaces=[" + prohibited.map { $0.name }.joined(separator: ",") + "]"
        }
        return text
    }

    // MARK: - Service helpers

    private static func serviceInstanceName(roomName: String, nickname: String) -> String {
        var label = roomName + LocalPlayP2PSpikeProtocol.instanceSuffix + nickname
        let bytes = Array(label.utf8)
        if bytes.count > LocalPlayP2PSpikeProtocol.maximumLabelBytes {
            label = String(decoding: bytes.prefix(LocalPlayP2PSpikeProtocol.maximumLabelBytes), as: UTF8.self)
        }
        return label.isEmpty ? "3ds2apple-p2p" : label
    }

    private static func txtRecord(roomName: String, passwordRequired: Bool) -> Data? {
        let record: [String: Data] = [
            "proto": Data(String(LocalPlayProtocol.version).utf8),
            "room": Data(roomName.utf8),
            "pw": Data((passwordRequired ? "1" : "0").utf8),
        ]
        return NetService.data(fromTXTRecord: record)
    }
}

// MARK: - Raw echo session

final class LocalPlayP2PEchoSession {
    var onProgress: ((UInt32, UInt32, UInt32, UInt64) -> Void)?
    var onError: ((String) -> Void)?

    private let connection: NWConnection
    private let initiator: Bool
    private let queue: DispatchQueue
    private var buffer = Data()
    private var sent: UInt32 = 0
    private var received: UInt32 = 0
    private var verified: UInt32 = 0
    private var bytes: UInt64 = 0
    private var expected: Int = 1
    private var closed = false

    init(connection: NWConnection, initiator: Bool, queue: DispatchQueue) {
        self.connection = connection
        self.initiator = initiator
        self.queue = queue
    }

    func start() {
        receiveNext()
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            self.connection.cancel()
        }
    }

    func sendBurst(count: UInt32, bytes: Int) {
        expected = bytes
        for index in 0..<Int(count) {
            let payload = LocalPlayP2PEchoSession.payload(index: index, size: bytes)
            queue.async { [weak self] in
                self?.sendFrame(payload)
            }
        }
    }

    private func sendFrame(_ payload: Data) {
        guard !closed else { return }
        var frame = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.onError?("send failed: " + String(describing: error))
        })
        if initiator {
            sent += 1
            report()
        }
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.queue.async {
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.consumeFrames()
                }
                if let error {
                    self.onError?("receive failed: " + String(describing: error))
                    self.closed = true
                    self.connection.cancel()
                    return
                }
                if isComplete {
                    self.closed = true
                    self.connection.cancel()
                    return
                }
                self.receiveNext()
            }
        }
    }

    private func consumeFrames() {
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length > 0, length <= 64 * 1024 else {
                onError?("bad echo frame length " + String(length))
                closed = true
                connection.cancel()
                return
            }
            let total = 4 + Int(length)
            guard buffer.count >= total else { return }
            let frame = buffer.prefix(total)
            let payload = Data(frame.dropFirst(4))
            buffer.removeFirst(total)
            received += 1
            bytes += UInt64(payload.count)
            if initiator {
                if payload.count == expected && LocalPlayP2PEchoSession.matchesPattern(payload) {
                    verified += 1
                }
            } else {
                sendFrame(payload)
            }
            report()
        }
    }

    private func report() {
        let sentValue = sent
        let receivedValue = received
        let verifiedValue = verified
        let byteValue = bytes
        DispatchQueue.main.async { [weak self] in
            self?.onProgress?(sentValue, receivedValue, verifiedValue, byteValue)
        }
    }

    private static func payload(index: Int, size: Int) -> Data {
        var data = Data(capacity: size)
        _ = index
        for offset in 0..<size {
            data.append(UInt8(offset % 251))
        }
        return data
    }

    private static func matchesPattern(_ data: Data) -> Bool {
        for (index, byte) in data.enumerated() where byte != UInt8(index % 251) {
            return false
        }
        return true
    }
}

// MARK: - Bidirectional relay pipe (P2P NWConnection <-> loopback socket)

final class LocalPlayP2PRelayPipe {
    private let connection: NWConnection
    private let fd: Int32
    private let queue = DispatchQueue(label: "3ds2apple.p2p.relay.pipe")
    private let lock = NSLock()
    private var closed = false
    private let onClose: () -> Void

    init(connection: NWConnection, fd: Int32, onClose: @escaping () -> Void) {
        self.connection = connection
        self.fd = fd
        self.onClose = onClose
    }

    func start() {
        receiveFromP2P()
        queue.async { [weak self] in
            self?.readFromSocket()
        }
    }

    func close() {
        let shouldClose: Bool = {
            lock.lock()
            defer { lock.unlock() }
            if closed { return false }
            closed = true
            return true
        }()
        guard shouldClose else { return }
        connection.cancel()
        Darwin.close(fd)
        onClose()
    }

    private func isClosed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private func receiveFromP2P() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.queue.async {
                if let data, !data.isEmpty {
                    self.writeAll(data)
                }
                if error != nil || isComplete || self.isClosed() {
                    self.close()
                } else {
                    self.receiveFromP2P()
                }
            }
        }
    }

    private func readFromSocket() {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while !isClosed() {
            let count = buffer.withUnsafeMutableBytes { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.read(fd, base, pointer.count)
            }
            if count <= 0 { break }
            let data = Data(buffer[0..<count])
            guard sendBlocking(data) else { break }
        }
        close()
    }

    private func sendBlocking(_ data: Data) -> Bool {
        guard !isClosed() else { return false }
        let semaphore = DispatchSemaphore(value: 0)
        var failed = false
        connection.send(content: data, completion: .contentProcessed { error in
            if error != nil { failed = true }
            semaphore.signal()
        })
        _ = semaphore.wait(timeout: .now() + 5)
        return !failed && !isClosed()
    }

    private func writeAll(_ data: Data) {
        guard !isClosed() else { return }
        data.withUnsafeBytes { pointer in
            guard let base = pointer.baseAddress else { return }
            var offset = 0
            while offset < pointer.count && !isClosed() {
                let written = Darwin.write(fd, base.advanced(by: offset), pointer.count - offset)
                if written <= 0 { return }
                offset += written
            }
        }
    }
}

// MARK: - Loopback helpers (guest listener / host dial)

final class LocalPlayP2PLoopbackServer {
    private let queue = DispatchQueue(label: "3ds2apple.p2p.loopback.listener")
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let onAccept: (Int32) -> Void

    init(onAccept: @escaping (Int32) -> Void) {
        self.onAccept = onAccept
    }

    func start() throws -> UInt16 {
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw LocalPlayP2PSpikeError.loopback("socket() failed: errno " + String(errno))
        }
        var reuse: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                Darwin.bind(socketFD, sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(socketFD)
            throw LocalPlayP2PSpikeError.loopback("bind(127.0.0.1) failed: errno " + String(errno))
        }
        guard Darwin.listen(socketFD, 4) == 0 else {
            Darwin.close(socketFD)
            throw LocalPlayP2PSpikeError.loopback("listen() failed: errno " + String(errno))
        }

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                getsockname(socketFD, sockAddress, &length)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(socketFD)
            throw LocalPlayP2PSpikeError.loopback("getsockname() failed: errno " + String(errno))
        }

        fd = socketFD
        let flags = fcntl(socketFD, F_GETFL, 0)
        _ = fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptAvailable()
        }
        source.resume()
        self.source = source
        return UInt16(bigEndian: bound.sin_port)
    }

    private func acceptAvailable() {
        for _ in 0..<8 {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { return }
            var noDelay: Int32 = 1
            setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
            onAccept(client)
        }
    }

    func stop() {
        source?.cancel()
        source = nil
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }
}

enum LocalPlayP2PLoopback {
    static func connect(port: UInt16) throws -> Int32 {
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw LocalPlayP2PSpikeError.loopback("socket() failed: errno " + String(errno))
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port.bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                Darwin.connect(socketFD, sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(socketFD)
            throw LocalPlayP2PSpikeError.loopback("connect(127.0.0.1:" + String(port) + ") failed: errno " + String(errno))
        }
        var noDelay: Int32 = 1
        setsockopt(socketFD, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
        return socketFD
    }
}

// MARK: - SwiftUI page

struct LocalPlayP2PSpikeView: View {
    @ObservedObject private var coordinator = LocalPlayCoordinator.shared
    @StateObject private var p2p = LocalPlayP2PSpikeCoordinator()

    @State private var hostName = LocalPlayProtocol.defaultRoomName
    @State private var hostPort = String(LocalPlayProtocol.defaultPort)
    @State private var hostPassword = ""
    @State private var nickname = ""
    @State private var joinPassword = ""
    @State private var selectedMode: LocalPlayP2PSpikeMode = .relay
    @State private var userNote: String?
    /// task-38 auto-run state; the product shell never compiles this view.
    @State private var autoStarted = false
    @State private var autoTask: Task<Void, Never>?
    @State private var autoStatus = "manual"
    @State private var autoResultPath: String?

    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            if LocalPlayP2PAutoLaunch.request != nil {
                Section {
                    Text(autoStatus)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("p2p-auto-status")
                    if let autoResultPath {
                        Text(verbatim: autoResultPath)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .accessibilityIdentifier("p2p-auto-result-path")
                    }
                    Text("P2PspikeAutoResult-<host|join>.json is written to the app Documents folder.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Auto run (diagnostic)")
                }
            }

            Section {
                LabeledContent("P2P", value: p2p.state.text)
                    .accessibilityIdentifier("p2p-state")
                if !p2p.relayNote.isEmpty {
                    Text(p2p.relayNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("p2p-relay-note")
                }
                LabeledContent("Room", value: roomStateText)
                    .accessibilityIdentifier("p2p-room-state")
                if let port = coordinator.status?.roomPort {
                    LabeledContent("Room port", value: String(port))
                }
                if !coordinator.localIPv4Addresses.isEmpty {
                    Text(verbatim: coordinator.localIPv4Addresses.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text("The room address above is the normal LAN address. A relayed guest's status address is 127.0.0.1, which this page never treats as a reachable LAN address.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } header: {
                Text("State")
            }

            Section {
                TextField("Room name", text: $hostName)
                TextField("Port", text: $hostPort)
                    .keyboardType(.numberPad)
                SecureField("Password (optional)", text: $hostPassword)
                Button("Open room + advertise relay host") { openRoomAndAdvertiseRelay() }
                    .accessibilityIdentifier("p2p-host-relay")
                Button("Advertise raw echo responder only") { advertiseEchoHost() }
                    .accessibilityIdentifier("p2p-host-echo")
                Text("The relay host keeps the Rust room on this device and dials 127.0.0.1:<roomPort> for every nearby P2P guest.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Host")
            }

            Section {
                TextField("Nickname", text: $nickname)
                SecureField("Room password (for relay join)", text: $joinPassword)
                Picker("Test", selection: $selectedMode) {
                    ForEach(LocalPlayP2PSpikeMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Button("Search nearby devices") { startBrowsing() }
                    .accessibilityIdentifier("p2p-browse")
                if p2p.peers.isEmpty {
                    Text("No nearby device yet. Both devices must keep this page open and use peer-to-peer Wi-Fi.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(p2p.peers.indices), id: \.self) { index in
                        let peer = p2p.peers[index]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(peer.name)
                            Text(peer.details)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button("Connect echo") { connect(peer: peer, mode: .echo) }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("p2p-connect-echo-" + String(index))
                                Button("Connect relay") { connect(peer: peer, mode: .relay) }
                                    .buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("p2p-connect-relay-" + String(index))
                            }
                            .accessibilityIdentifier("p2p-peer-" + String(index))
                        }
                    }
                }
            } header: {
                Text("Guest")
            }

            Section {
                LabeledContent("Sent", value: String(p2p.echoSent))
                LabeledContent("Received", value: String(p2p.echoReceived))
                LabeledContent("Verified", value: String(p2p.echoVerified))
                    .accessibilityIdentifier("p2p-echo-verified")
                LabeledContent("Bytes", value: String(p2p.echoBytes))
                Button("Send 100 x 1 KiB echo") {
                    p2p.runEcho()
                }
                .disabled(p2p.state != .connected)
                .accessibilityIdentifier("p2p-echo-run")
            } header: {
                Text("Raw P2P echo")
            }

            Section {
                if let status = coordinator.status {
                    LabeledContent("State", value: status.state.rawValue)
                    if let room = status.room {
                        LabeledContent("Room", value: room.name)
                    }
                    if status.members.isEmpty {
                        Text("No one in the room yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(status.members) { member in
                            Text(member.nickname)
                        }
                    }
                    if let message = status.error?.message, !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } else {
                    Text("No room status yet.")
                        .foregroundStyle(.secondary)
                }
                Button("Leave room / stop P2P", role: .destructive) {
                    coordinator.leave()
                    p2p.stop()
                    userNote = nil
                    coordinator.refresh()
                }
                .accessibilityIdentifier("p2p-stop")
            } header: {
                Text("Room")
            }

            if let userNote {
                Section {
                    Text(userNote)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("p2p-note")
                }
            }

            Section {
                ForEach(p2p.notes.suffix(30), id: \.self) { line in
                    Text(verbatim: line)
                        .font(.caption2.monospaced())
                }
            } header: {
                Text("Log")
            } footer: {
                Text("Diagnostic-only M0 spike. The product shell never compiles this page; the diagnostic build injects NSBonjourServices _3ds2apple-p2p._tcp at packaging time.")
            }
        }
        .navigationTitle("P2P spike (diagnostic)")
        .accessibilityIdentifier("room-p2p-spike-view")
        .onAppear {
            if nickname.isEmpty { nickname = coordinator.defaultNickname }
            coordinator.start()
            coordinator.refresh()
            startP2PAutoIfRequested()
        }
        .onDisappear {
            autoTask?.cancel()
            autoTask = nil
            p2p.stop()
            coordinator.stop()
        }
        .onReceive(poll) { _ in
            coordinator.refresh()
        }
    }

    // MARK: - Auto run (task-38, diagnostic only)

    private func startP2PAutoIfRequested() {
        guard !autoStarted, let request = LocalPlayP2PAutoLaunch.request else { return }
        autoStarted = true
        autoStatus = "auto " + request.roleName + " (" + request.modeName + ") starting"
        print("P2PspikeAuto: request role=\(request.roleName) mode=\(request.modeName) timeout=\(Int(request.timeout))")
        AppLog.log("[3ds2apple] P2P spike auto: starting %@ %@",
                   request.roleName, request.modeName)
        autoTask = Task { @MainActor in
            await runP2PAuto(request)
        }
    }

    private func runP2PAuto(_ request: LocalPlayP2PAutoLaunch.Request) async {
        var payload = autoBasePayload(request)
        payload["result"] = "STARTING"
        writeAutoResult(request, payload)
        switch request.role {
        case .host:
            payload = await runP2PAutoHost(request, payload)
        case .join(let target):
            payload = await runP2PAutoJoin(request, target: target, payload)
        }
        payload["endedAt"] = ISO8601DateFormatter().string(from: Date())
        payload = fillAutoSnapshot(payload)
        payload["result"] = payload["result"] as? String ?? "UNKNOWN"
        writeAutoResult(request, payload)
        autoStatus = "auto " + request.roleName + " " + (payload["result"] as? String ?? "UNKNOWN")
        print("P2PspikeAuto: finished role=\(request.roleName) result=\(payload["result"] as? String ?? "UNKNOWN")")
        AppLog.log("[3ds2apple] P2P spike auto: finished %@ %@",
                   request.roleName, payload["result"] as? String ?? "UNKNOWN")
    }

    private func runP2PAutoHost(_ request: LocalPlayP2PAutoLaunch.Request,
                                _ payload: [String: Any]) async -> [String: Any] {
        var result = payload
        userNote = nil
        if request.relay {
            hostPort = "0"
            openRoomAndAdvertiseRelay()
            let roomUp = await waitForAuto(seconds: 5) { self.coordinator.effectivePort != nil }
            guard roomUp, userNote == nil else {
                result["result"] = "FAIL"
                result["reason"] = userNote ?? "the room did not open"
                writeAutoResult(request, result)
                return result
            }
        } else {
            advertiseEchoHost()
        }
        if case .failed(let message) = p2p.state {
            result["result"] = "FAIL"
            result["reason"] = message
            autoStatus = "host FAIL: " + message
            writeAutoResult(request, result)
            return result
        }
        result["advertisedName"] = p2p.advertisedName
        result["result"] = "RUNNING"
        autoStatus = "host " + request.modeName + " advertising " + p2p.advertisedName
        writeAutoResult(request, result)

        let deadline = Date().addingTimeInterval(request.timeout)
        var lastWrite = Date()
        while Date() < deadline {
            if Task.isCancelled {
                result["result"] = "CANCELLED"
                return result
            }
            result = fillAutoSnapshot(result)
            result["result"] = "RUNNING"
            let members = coordinator.status?.members.count ?? 0
            autoStatus = "host " + request.modeName
                + ": accepted=" + String(p2p.acceptedPeerCount)
                + " echoReceived=" + String(p2p.echoReceived)
                + " members=" + String(members)
                + " p2p=" + p2p.state.text
            if request.relay {
                if p2p.acceptedPeerCount > 0 && members >= 2 { break }
            } else if p2p.acceptedPeerCount > 0 && p2p.echoReceived > 0 {
                break
            }
            if Date().timeIntervalSince(lastWrite) >= 2 {
                writeAutoResult(request, result)
                lastWrite = Date()
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        result = fillAutoSnapshot(result)
        if request.relay {
            let members = coordinator.status?.members.count ?? 0
            let ok = p2p.acceptedPeerCount > 0 && members >= 2
            result["result"] = ok ? "PASS" : "TIMEOUT"
            result["reason"] = ok ? "a guest joined the relayed room" : "no relayed guest joined before the timeout"
        } else {
            let ok = p2p.acceptedPeerCount > 0 && p2p.echoReceived > 0
            result["result"] = ok ? "PASS" : "TIMEOUT"
            result["reason"] = ok ? "the guest connected and raw echo arrived" : "no raw echo arrived before the timeout"
        }
        autoStatus = "host " + request.modeName + " " + (result["result"] as? String ?? "?")
            + " accepted=" + String(p2p.acceptedPeerCount)
            + " echoReceived=" + String(p2p.echoReceived)
        writeAutoResult(request, result)
        return result
    }

    private func runP2PAutoJoin(_ request: LocalPlayP2PAutoLaunch.Request,
                                target: String,
                                _ payload: [String: Any]) async -> [String: Any] {
        var result = payload
        result["targetName"] = target
        result["result"] = "BROWSING"
        autoStatus = "join: browsing for " + target
        writeAutoResult(request, result)
        p2p.startBrowsing()

        let discovery = await waitForAuto(seconds: min(30, request.timeout)) {
            !self.p2p.peers.isEmpty
        }
        guard discovery, let peer = matchAutoPeer(target) else {
            result = fillAutoSnapshot(result)
            result["result"] = "FAIL"
            result["reason"] = "no nearby peer was discovered"
            autoStatus = "join FAIL: no peer"
            writeAutoResult(request, result)
            return result
        }
        result["peerFound"] = true
        result["peerName"] = peer.name
        result["peerInterfaces"] = peer.interfaceSummary
        result["awdl0Available"] = peer.awdlInterface != nil
        result["result"] = "CONNECTING"
        autoStatus = "join: connecting to " + peer.name
        writeAutoResult(request, result)

        connect(peer: peer, mode: request.relay ? .relay : .echo)

        if request.relay {
            let relayUp = await waitForAuto(seconds: request.timeout) {
                self.p2p.state == .relaying && self.coordinator.status?.state == .connected
            }
            result = fillAutoSnapshot(result)
            let members = coordinator.status?.members.count ?? 0
            let ok = relayUp && members >= 2
            result["result"] = ok ? "PASS" : "FAIL"
            result["reason"] = ok
                ? "relayed room connected with the host"
                : "relay room did not connect before the timeout"
        } else {
            let connected = await waitForAuto(seconds: min(20, request.timeout)) {
                self.p2p.state == .connected
            }
            result = fillAutoSnapshot(result)
            if connected {
                result["result"] = "ECHO"
                autoStatus = "join: connected, sending 100 x 1 KiB echo"
                writeAutoResult(request, result)
                p2p.runEcho(count: 100, bytes: 1024)
                let echoOK = await waitForAuto(seconds: request.timeout) {
                    self.p2p.echoVerified >= 100
                }
                result = fillAutoSnapshot(result)
                result["echoOK"] = echoOK
                result["result"] = echoOK ? "PASS" : "FAIL"
                result["reason"] = echoOK
                    ? "100 x 1 KiB raw echo verified"
                    : "echo did not verify 100 messages before the timeout"
            } else {
                result["echoOK"] = false
                result["result"] = "FAIL"
                result["reason"] = "the P2P connection did not become ready"
            }
        }
        autoStatus = "join " + (result["result"] as? String ?? "?")
            + " p2p=" + p2p.state.text
            + " verified=" + String(p2p.echoVerified)
            + " room=" + (coordinator.status?.state.rawValue ?? "none")
        writeAutoResult(request, result)
        return result
    }

    private func autoBasePayload(_ request: LocalPlayP2PAutoLaunch.Request) -> [String: Any] {
        var payload: [String: Any] = [
            "role": request.roleName,
            "mode": request.modeName,
            "diag": true,
            "startedAt": ISO8601DateFormatter().string(from: Date()),
            "timeoutSeconds": Int(request.timeout),
        ]
        switch request.role {
        case .host:
            payload["requestedRole"] = "host"
        case .join(let name):
            payload["requestedRole"] = "join"
            payload["targetName"] = name
        }
        return payload
    }

    private func fillAutoSnapshot(_ payload: [String: Any]) -> [String: Any] {
        var result = payload
        result["p2pState"] = p2p.state.text
        result["advertisedName"] = p2p.advertisedName
        result["acceptedPeers"] = p2p.acceptedPeerCount
        result["currentAttempt"] = p2p.currentAttempt
        result["echoSent"] = Int(p2p.echoSent)
        result["echoReceived"] = Int(p2p.echoReceived)
        result["echoVerified"] = Int(p2p.echoVerified)
        result["echoBytes"] = Int(p2p.echoBytes)
        result["roomState"] = coordinator.status?.state.rawValue ?? "none"
        result["roomAddress"] = coordinator.status?.address ?? ""
        result["roomError"] = coordinator.status?.error?.message ?? ""
        result["members"] = coordinator.status?.members.map {
            ["nickname": $0.nickname, "game": $0.game ?? "", "mac": $0.mac ?? ""]
        } ?? [[String: String]]()
        result["notes"] = Array(p2p.notes.suffix(40))
        result["autoStatus"] = autoStatus
        return result
    }

    private func writeAutoResult(_ request: LocalPlayP2PAutoLaunch.Request,
                                 _ payload: [String: Any]) {
        let filled = fillAutoSnapshot(payload)
        if let url = LocalPlayP2PAutoLaunch.writeResult(roleName: request.roleName,
                                                        payload: filled) {
            autoResultPath = url.lastPathComponent
        }
    }

    private func matchAutoPeer(_ target: String) -> LocalPlayP2PSpikePeer? {
        let wanted = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return p2p.peers.first }
        if let exact = p2p.peers.first(where: { $0.name == wanted }) { return exact }
        if let contains = p2p.peers.first(where: {
            $0.name.localizedCaseInsensitiveContains(wanted)
        }) {
            return contains
        }
        return p2p.peers.first
    }

    private func waitForAuto(seconds: TimeInterval,
                             _ predicate: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return predicate()
    }

    private var roomStateText: String {
        guard let status = coordinator.status else { return "none" }
        return status.state.rawValue
    }

    private func nicknameOrDefault() -> String {
        coordinator.nicknameForRequest(nickname)
    }

    private func openRoomAndAdvertiseRelay() {
        let port = UInt16(hostPort) ?? LocalPlayProtocol.defaultPort
        coordinator.host(roomName: LocalPlayRoomName.normalized(hostName),
                         port: port,
                         password: hostPassword,
                         nickname: nicknameOrDefault())
        coordinator.refresh()
        guard let roomPort = coordinator.effectivePort else {
            userNote = "The room did not open; check the product page / log for the runtime error kind."
            return
        }
        userNote = nil
        p2p.startAdvertising(mode: .relay,
                             roomPort: roomPort,
                             roomName: LocalPlayRoomName.normalized(hostName),
                             passwordRequired: !hostPassword.isEmpty,
                             nickname: nicknameOrDefault())
    }

    private func advertiseEchoHost() {
        p2p.startAdvertising(mode: .echo,
                             roomPort: nil,
                             roomName: LocalPlayRoomName.normalized(hostName),
                             passwordRequired: false,
                             nickname: nicknameOrDefault())
    }

    private func startBrowsing() {
        userNote = nil
        p2p.startBrowsing()
    }

    private func connect(peer: LocalPlayP2PSpikePeer, mode: LocalPlayP2PSpikeMode) {
        selectedMode = mode
        p2p.connect(to: peer, mode: mode) { port in
            guard mode == .relay else { return }
            let address = "127.0.0.1:" + String(port)
            coordinator.join(address: address,
                             password: joinPassword,
                             nickname: nicknameOrDefault())
            coordinator.refresh()
        }
    }
}

#endif
