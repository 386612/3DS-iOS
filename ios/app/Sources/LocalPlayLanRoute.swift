//
//  LocalPlayLanRoute.swift
//  3ds2apple
//
//  Diagnostic-only LAN route probe (task-41): the guest room client is forced
//  to use the Wi-Fi interface source address (en0 IPv4) instead of letting the
//  OS pick a tunnel/cellular/other adapter. The Rust room still runs its normal
//  room handshake; this file only bridges the guest's local loopback join to a
//  source-bound outbound TCP socket.
//
//  The host listener remains all-interfaces: this probe answers "is the failed
//  B->A join caused by the guest source/route selection?" without changing the
//  room protocol, GamePack or FFI. The product shell does not compile this file.
//
//  Evidence from S2Arm (read-only, Apache-2.0): they also select a local source
//  address for the target and bind it before connecting; we reimplement that
//  idea independently in diag-only Swift.
//

#if THREEDS2APPLE_DIAG_LOCAL_PLAY

import Combine
import Darwin
import Foundation
import SwiftUI

struct LocalPlayLANSource: Identifiable, Equatable {
    let name: String
    let address: String

    var id: String { name + "|" + address }
}

enum LocalPlayLANRouteError: LocalizedError {
    case interface(String)
    case target(String)
    case socket(String)
    case connect(String)

    var errorDescription: String? {
        switch self {
        case .interface(let text): return "Wi-Fi source: " + text
        case .target(let text): return "Target: " + text
        case .socket(let text): return "Socket: " + text
        case .connect(let text): return "Connect: " + text
        }
    }
}

enum LocalPlayLANRoute {
    /// IPv4 source addresses of this device, Wi-Fi/en0 first. VPN/tunnel names
    /// are rejected; bridge/en* stay visible so a Personal Hotspot client still
    /// has a source, but en0 is the normal home-Wi-Fi choice.
    static func sources() -> [LocalPlayLANSource] {
        var result: [LocalPlayLANSource] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            if name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("tun")
                || name.hasPrefix("ipsec") || name.hasPrefix("ppp") { continue }

            var socketAddress = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee
            }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let converted = buffer.withUnsafeMutableBufferPointer { pointer in
                inet_ntop(AF_INET, &socketAddress.sin_addr, pointer.baseAddress,
                          socklen_t(INET_ADDRSTRLEN))
            }
            guard converted != nil else { continue }
            let text = String(cString: buffer)
            if text.isEmpty || text == "0.0.0.0" { continue }
            let source = LocalPlayLANSource(name: name, address: text)
            if !result.contains(where: { $0.name == source.name && $0.address == source.address }) {
                result.append(source)
            }
        }
        return result.sorted { lhs, rhs in
            let left = rank(lhs.name)
            let right = rank(rhs.name)
            if left != right { return left < right }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.address < rhs.address
        }
    }

    static func preferredSource() -> LocalPlayLANSource? {
        let all = sources()
        return all.first(where: { $0.name == "en0" })
            ?? all.first(where: { $0.name.hasPrefix("en") })
            ?? all.first(where: { $0.name.hasPrefix("bridge") })
            ?? all.first
    }

    static func rank(_ name: String) -> Int {
        if name == "en0" { return 0 }
        if name.hasPrefix("en") { return 1 }
        if name.hasPrefix("bridge") { return 2 }
        return 3
    }

    /// Parses the page's "IPv4:port" target. IPv4 is intentional: the source
    /// bind is IPv4-only and the QA matrix uses the host's Wi-Fi IPv4 address.
    static func parseTarget(_ raw: String) -> (host: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.lastIndex(of: ":") else { return nil }
        let host = String(trimmed[..<colon])
        let portText = String(trimmed[trimmed.index(after: colon)...])
        guard !host.isEmpty, let port = UInt16(portText), port > 0 else { return nil }
        var address = in_addr()
        let okay = host.withCString { inet_pton(AF_INET, $0, &address) }
        guard okay == 1 else { return nil }
        return (host, port)
    }
}

// MARK: - Source-bound connect helper (shared by the relay and the probe)

enum LocalPlayLANConnect {
    /// Connects from an explicit local IPv4 source with a poll-based timeout.
    /// Failures carry source/target and the raw errno so the result can say
    /// "No route", "timeout" or "refused" instead of only the Rust local reset.
    static func boundConnect(source: String, targetHost: String, targetPort: UInt16,
                             timeout: TimeInterval = 5) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LocalPlayLANRouteError.socket("socket() failed: errno " + String(errno))
        }
        var success = false
        defer { if !success { Darwin.close(fd) } }

        let originalFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK)

        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = in_port_t(0)
        guard source.withCString({ inet_pton(AF_INET, $0, &local.sin_addr) }) == 1 else {
            throw LocalPlayLANRouteError.interface("not an IPv4 source: " + source)
        }
        let bound = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                Darwin.bind(fd, sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            throw LocalPlayLANRouteError.interface("bind(" + source + ") failed: errno "
                + String(errno))
        }

        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = in_port_t(targetPort.bigEndian)
        guard targetHost.withCString({ inet_pton(AF_INET, $0, &remote.sin_addr) }) == 1 else {
            throw LocalPlayLANRouteError.target("not an IPv4 target: " + targetHost)
        }
        let connectResult = withUnsafePointer(to: &remote) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                Darwin.connect(fd, sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult != 0 {
            guard errno == EINPROGRESS else {
                throw LocalPlayLANRouteError.connect("connect(" + targetHost + ":"
                    + String(targetPort) + ") via " + source + " failed: errno " + String(errno))
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let polled = withUnsafeMutablePointer(to: &descriptor) { pointer in
                Darwin.poll(pointer, 1, Int32(timeout * 1000))
            }
            guard polled > 0 else {
                throw LocalPlayLANRouteError.connect("connect(" + targetHost + ":"
                    + String(targetPort) + ") via " + source + " timed out after "
                    + String(Int(timeout)) + "s (poll errno " + String(errno) + ")")
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            let gotError = getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            guard gotError == 0, socketError == 0 else {
                throw LocalPlayLANRouteError.connect("connect(" + targetHost + ":"
                    + String(targetPort) + ") via " + source + " failed: errno "
                    + String(socketError == 0 ? errno : socketError))
            }
        }

        _ = fcntl(fd, F_SETFL, originalFlags)
        var noDelay: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
        success = true
        return fd
    }

    static func probe(source: String, targetHost: String, targetPort: UInt16) throws -> String {
        let fd = try boundConnect(source: source, targetHost: targetHost,
                                  targetPort: targetPort)
        Darwin.close(fd)
        return "TCP connect OK via " + source + " -> " + targetHost + ":" + String(targetPort)
    }
}

// MARK: - Coordinator used by the diagnostic page

@MainActor
final class LocalPlayLANRouteCoordinator: ObservableObject {
    @Published private(set) var sources: [LocalPlayLANSource] = []
    @Published private(set) var status = "idle"
    @Published private(set) var error: String?
    @Published private(set) var probeStatus = ""
    @Published private(set) var probeOK: Bool?

    private var relay: LocalPlayLANRouteRelay?

    var preferredSource: LocalPlayLANSource? {
        sources.first(where: { $0.name == "en0" })
            ?? sources.first(where: { $0.name.hasPrefix("en") })
            ?? sources.first(where: { $0.name.hasPrefix("bridge") })
            ?? sources.first
    }

    func refreshSources() {
        sources = LocalPlayLANRoute.sources()
        if sources.isEmpty {
            status = "no IPv4 source (connect Wi-Fi first)"
        } else if status == "idle" || status.hasPrefix("no IPv4") {
            let source = preferredSource
            status = "source: " + (source?.name ?? "?") + " " + (source?.address ?? "?")
        }
    }

    /// Direct source-bound TCP probe before any room join. It separates
    /// "the Wi-Fi route cannot reach A at all" (No route/timeout) from a relay
    /// or room-protocol problem.
    @discardableResult
    func probeTCPConnect(address: String) -> Bool {
        error = nil
        probeOK = nil
        guard let target = LocalPlayLANRoute.parseTarget(address) else {
            probeStatus = "target must be IPv4:port"
            error = probeStatus
            return false
        }
        guard let source = preferredSource else {
            probeStatus = "no Wi-Fi IPv4 source"
            error = probeStatus
            return false
        }
        do {
            probeStatus = try LocalPlayLANConnect.probe(source: source.address,
                                                        targetHost: target.host,
                                                        targetPort: target.port)
            probeOK = true
            AppLog.log("[3ds2apple] LANRoute probe: %@", probeStatus)
            return true
        } catch {
            probeOK = false
            probeStatus = String(describing: error)
            self.error = probeStatus
            AppLog.log("[3ds2apple] LANRoute probe failed: %@", probeStatus)
            return false
        }
    }

    func joinBound(address: String, password: String, nickname: String) {
        error = nil
        guard let target = LocalPlayLANRoute.parseTarget(address) else {
            error = "Target must be IPv4:port, e.g. 192.168.1.11:24873"
            status = "failed"
            return
        }
        guard let source = preferredSource else {
            error = "No Wi-Fi IPv4 source; connect this device to the target Wi-Fi/hotspot first"
            status = "failed"
            return
        }
        stop()
        guard probeTCPConnect(address: address) else {
            status = "probe failed; relay not started"
            return
        }
        status = "binding " + source.name + " " + source.address + " -> " + target.host + ":" + String(target.port)
        let relay = LocalPlayLANRouteRelay(source: source.address,
                                           targetHost: target.host,
                                           targetPort: target.port)
        relay.onStatus = { [weak self] text in
            DispatchQueue.main.async {
                self?.status = text
                AppLog.log("[3ds2apple] LANRoute: %@", text)
            }
        }
        relay.onFailure = { [weak self] text in
            DispatchQueue.main.async {
                self?.error = "relay: " + text
                self?.status = "failed"
                AppLog.log("[3ds2apple] LANRoute relay failed: %@", text)
            }
        }
        do {
            let localPort = try relay.start()
            self.relay = relay
            status = "relay 127.0.0.1:" + String(localPort) + " via " + source.address
                + " -> " + target.host + ":" + String(target.port)
            print("LANRoute: local relay 127.0.0.1:" + String(localPort)
                  + " source " + source.address + " target " + target.host + ":" + String(target.port))
            if let joinError = LocalPlayRuntime.join(address: "127.0.0.1:" + String(localPort),
                                                     password: password,
                                                     nickname: nickname) {
                error = "room join: " + joinError
                status = "failed"
                relay.stop()
                self.relay = nil
            }
        } catch {
            self.error = String(describing: error)
            status = "failed"
            relay.stop()
            self.relay = nil
        }
    }

    func stop() {
        relay?.stop()
        relay = nil
    }
}

// MARK: - Loopback relay with a source-bound outbound socket

final class LocalPlayLANRouteRelay {
    private let source: String
    private let targetHost: String
    private let targetPort: UInt16
    private var listener: LocalPlayP2PLoopbackServer?
    private var pipe: LocalPlayLANPipe?
    private var stopped = false
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    init(source: String, targetHost: String, targetPort: UInt16) {
        self.source = source
        self.targetHost = targetHost
        self.targetPort = targetPort
    }

    func start() throws -> UInt16 {
        let listener = try LocalPlayP2PLoopbackServer { [weak self] fd in
            self?.handleLocal(fd)
        }
        let port = try listener.start()
        self.listener = listener
        return port
    }

    func stop() {
        stopped = true
        pipe?.close()
        pipe = nil
        listener?.stop()
        listener = nil
    }

    private func handleLocal(_ fd: Int32) {
        guard !stopped else {
            Darwin.close(fd)
            return
        }
        let connecting = "outbound connecting " + source + " -> "
            + targetHost + ":" + String(targetPort)
        onStatus?(connecting)
        do {
            let remote = try LocalPlayLANConnect.boundConnect(source: source,
                                                              targetHost: targetHost,
                                                              targetPort: targetPort)
            let pipe = LocalPlayLANPipe(local: fd, remote: remote)
            self.pipe = pipe
            onStatus?("outbound connected " + source + " -> " + targetHost + ":" + String(targetPort))
            pipe.start { [weak self] in
                DispatchQueue.main.async {
                    self?.pipe = nil
                }
            }
        } catch {
            onFailure?(String(describing: error))
            Darwin.close(fd)
            DispatchQueue.main.async {
                self.pipe = nil
            }
        }
    }


}

/// One relay queue, two blocking sockets with short receive timeouts: enough
/// for the room's small stream without a thread per direction.
final class LocalPlayLANPipe {
    private let local: Int32
    private let remote: Int32
    private let queue = DispatchQueue(label: "3ds2apple.lanroute.pipe")
    private var closed = false
    private let lock = NSLock()

    init(local: Int32, remote: Int32) {
        self.local = local
        self.remote = remote
        Self.setTimeouts(local)
        Self.setTimeouts(remote)
    }

    func start(onClose: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pump()
            self.close()
            DispatchQueue.main.async(execute: onClose)
        }
    }

    func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        Darwin.shutdown(local, SHUT_RDWR)
        Darwin.shutdown(remote, SHUT_RDWR)
        Darwin.close(local)
        Darwin.close(remote)
    }

    private func isClosed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private static func setTimeouts(_ fd: Int32) {
        var timeout = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private func pump() {
        var localBuffer = [UInt8](repeating: 0, count: 16 * 1024)
        var remoteBuffer = [UInt8](repeating: 0, count: 16 * 1024)
        while !isClosed() {
            let localRead = localBuffer.withUnsafeMutableBytes { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.read(local, base, pointer.count)
            }
            if localRead > 0 {
                if !writeAll(remote, localBuffer, localRead) { break }
            } else if localRead == 0 {
                break
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                break
            }

            let remoteRead = remoteBuffer.withUnsafeMutableBytes { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.read(remote, base, pointer.count)
            }
            if remoteRead > 0 {
                if !writeAll(local, remoteBuffer, remoteRead) { break }
            } else if remoteRead == 0 {
                break
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                break
            }
        }
    }

    private func writeAll(_ fd: Int32, _ buffer: [UInt8], _ count: Int) -> Bool {
        var offset = 0
        while offset < count && !isClosed() {
            let written = buffer.withUnsafeBytes { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), count - offset)
            }
            if written <= 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }
}

#endif
