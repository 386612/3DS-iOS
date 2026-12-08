//
//  LocalPlayDiagnosticsExtras.swift
//  3ds2apple
//
//  Diagnostic-only Local Play page (0.6.1 M1b): raw status JSON schema 2, the
//  100 x 1 KiB echo test, the member MAC/protocol fields and the -autoRoom*
//  headless hooks. The product page (LocalPlayView) never contains these
//  controls and the product shell does not compile this file.
//
//  Compiled only with THREEDS2APPLE_DIAG_LOCAL_PLAY, set by
//  scripts/build-ios-app.sh --diag-local-play (the M1c build task owns the
//  script flag; this file only consumes it). It reuses the product coordinator
//  for host/join/leave/status and adds the echo FFI + JSON readback.
//

#if THREEDS2APPLE_DIAG_LOCAL_PLAY

import Combine
import SwiftUI

/// The diagnostic Local Play page, linked from the product page and the Debug
/// page in diagnostic builds only.
struct LocalPlayDiagnosticsPage: View {
    @ObservedObject private var coordinator = LocalPlayCoordinator.shared
    @StateObject private var lanRoute = LocalPlayLANRouteCoordinator()

    @State private var hostPort = "24873"
    @State private var hostName = "3ds2apple"
    @State private var hostPassword = ""
    @State private var joinAddress = ""
    @State private var joinPassword = ""
    @State private var nickname = ""
    @State private var errorText: String?
    /// Set once when a -autoRoom* headless run started, so the page cannot run
    /// it twice on later re-appearances.
    @State private var autoStarted = false

    /// Drains the echo mailbox and re-reads the raw status while visible.
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                if coordinator.localIPv4Addresses.isEmpty {
                    Text("No LAN IPv4 address. Connect this device to Wi-Fi or a hotspot.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.localIPv4Addresses, id: \.self) { address in
                        Text(verbatim: address + ":" + displayPort)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("This device")
            }
            .accessibilityIdentifier("room-local-address")

            Section {
                if lanRoute.sources.isEmpty {
                    Text("No Wi-Fi IPv4 source found. Connect this device to the target Wi-Fi/hotspot first.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(lanRoute.sources) { source in
                        Text(verbatim: source.name + "  " + source.address)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    if let preferred = lanRoute.preferredSource {
                        LabeledContent("Preferred source", value: preferred.name + " " + preferred.address)
                            .accessibilityIdentifier("room-bind-source-preferred")
                    }
                }
                Button("Join room bound to Wi-Fi source") { joinBoundRoom() }
                    .accessibilityIdentifier("room-bind-source-join")
                Button("Test TCP connect (Wi-Fi source)") {
                    lanRoute.refreshSources()
                    _ = lanRoute.probeTCPConnect(address: joinAddress)
                }
                .accessibilityIdentifier("room-bind-source-probe")
                if !lanRoute.probeStatus.isEmpty {
                    Text(lanRoute.probeStatus)
                        .font(.caption)
                        .foregroundStyle(lanRoute.probeOK == true ? .green : .orange)
                        .accessibilityIdentifier("room-bind-source-probe-status")
                }
                if lanRoute.status != "idle" {
                    Text(lanRoute.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("room-bind-source-status")
                }
                if let error = lanRoute.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("room-bind-source-error")
                }
            } header: {
                Text("Wi-Fi source route (diagnostic)")
            } footer: {
                Text("Guest only: the room client is bound to the selected Wi-Fi source address (en0 first). The host listener stays all-interfaces. Use the normal Join button for the hotspot regression.")
            }

            Section {
                NavigationLink {
                    LocalPlayP2PSpikeView()
                } label: {
                    Text("P2P spike (Network.framework peer-to-peer)")
                }
                .accessibilityIdentifier("room-p2p-spike-link")
            } header: {
                Text("P2P spike (diagnostic)")
            } footer: {
                Text("AWDL/peer-to-peer transport + loopback relay spike. Diagnostic builds only; the product shell does not compile it.")
            }

            Section {
                TextField("Room name", text: $hostName)
                TextField("Port", text: $hostPort)
                    .keyboardType(.numberPad)
                SecureField("Password (optional)", text: $hostPassword)
                Button("Open room") { openRoom() }
                    .accessibilityIdentifier("room-host-button")
            } header: {
                Text("Open a room")
            }

            Section {
                TextField("Address (IP:port)", text: $joinAddress)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password (optional)", text: $joinPassword)
                TextField("Nickname", text: $nickname)
                    .textInputAutocapitalization(.never)
                Button("Join room") { joinRoom() }
                    .accessibilityIdentifier("room-join-button")
            } header: {
                Text("Join a room")
            }

            Section {
                statusRows
            } header: {
                Text("Status")
            }

            Section {
                Button("Send 100 x 1 KiB") { runEcho() }
                    .disabled(!roomIsUp)
                    .accessibilityIdentifier("room-echo-run")
                echoRows
            } header: {
                Text("Echo test")
            } footer: {
                Text("Run it on both devices after they are in the same room; each device sends 100 messages of 1 KiB and verifies what arrives.")
            }

            Section {
                if let raw = coordinator.lastRawStatusJSON, !raw.isEmpty {
                    Text(verbatim: raw)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("room-raw-status")
                } else {
                    Text("No status yet.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Raw status JSON")
            }

            if let errorText {
                Section {
                    Text(errorText)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("room-error")
                }
            }

            Section {
                Button("Leave room", role: .destructive) {
                    lanRoute.stop()
                    coordinator.leave()
                    errorText = nil
                    refresh()
                }
                .accessibilityIdentifier("room-leave-button")
            }
        }
        .navigationTitle("Local Play (diagnostic)")
        .onAppear {
            if nickname.isEmpty { nickname = coordinator.defaultNickname }
            coordinator.start()
            lanRoute.refreshSources()
            refresh()
            startAutoRunIfRequested()
        }
        .onDisappear {
            lanRoute.stop()
            coordinator.stop()
        }
        .onReceive(poll) { _ in
            LocalPlayRuntime.pollEcho()
            refresh()
        }
    }

    /// "24873", or the room's real port once it is open.
    private var displayPort: String {
        if let port = coordinator.effectivePort { return String(port) }
        return hostPort
    }

    private var roomIsUp: Bool {
        coordinator.status?.isRoomUp == true
    }

    @ViewBuilder
    private var statusRows: some View {
        if let status = coordinator.status {
            LabeledContent("State", value: status.state.rawValue)
                .accessibilityIdentifier("room-status-state")
            if let role = status.role {
                LabeledContent("Role", value: role.rawValue)
            }
            if let room = status.room {
                LabeledContent("Room", value: room.name)
                LabeledContent("Protocol", value: String(room.protocolVersion ?? 0))
                    .accessibilityIdentifier("room-protocol")
                LabeledContent("Password", value: room.requiresPassword ? "required" : "not required")
            }
            if !status.address.isEmpty {
                LabeledContent("Address", value: status.address)
            } else if let port = status.roomPort {
                LabeledContent("Port", value: String(port))
            }
            if status.elapsedMs > 0 {
                LabeledContent("Elapsed", value: String(status.elapsedMs) + " ms")
            }
            if status.members.isEmpty {
                Text("No one in the room yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(status.members) { member in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.nickname)
                        if let mac = member.mac, !mac.isEmpty {
                            Text(mac)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("room-member-" + (member.mac ?? member.nickname))
                }
            }
            if let message = status.error?.message, !message.isEmpty {
                Text(message)
                    .foregroundStyle(.red)
            }
        } else {
            Text("No status yet.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var echoRows: some View {
        if let echo = coordinator.status?.echo {
            LabeledContent("Sent", value: String(echo.sent ?? 0))
            LabeledContent("Received", value: String(echo.received ?? 0))
            LabeledContent("Verified", value: String(echo.verified ?? 0))
                .accessibilityIdentifier("room-echo-verified")
            LabeledContent("Bytes", value: String(echo.bytes ?? 0))
            if (echo.sent ?? 0) > 0 && (echo.verified ?? 0) >= (echo.sent ?? 0) {
                Label("Echo test passed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("room-echo-passed")
            }
        }
    }

    private func refresh() {
        coordinator.refresh()
        if let status = coordinator.status, status.isFailed {
            let message = status.error?.message ?? ""
            errorText = message.isEmpty ? "Local Play request failed." : message
        } else {
            errorText = nil
        }
    }

    private func openRoom() {
        let port = UInt16(hostPort) ?? 24873
        coordinator.host(roomName: LocalPlayRoomName.normalized(hostName),
                         port: port,
                         password: hostPassword,
                         nickname: nicknameOrDefault())
        refresh()
    }

    private func joinRoom() {
        let address = joinAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            errorText = L10n.tr("Type the other device's address (IP:port).")
            return
        }
        coordinator.join(address: address,
                         password: joinPassword,
                         nickname: nicknameOrDefault())
        refresh()
    }

    private func joinBoundRoom() {
        let address = joinAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            errorText = "Type the other device's IPv4:port first."
            return
        }
        lanRoute.refreshSources()
        lanRoute.joinBound(address: address,
                           password: joinPassword,
                           nickname: nicknameOrDefault())
        refresh()
    }

    private func nicknameOrDefault() -> String {
        coordinator.nicknameForRequest(nickname)
    }

    private func runEcho(count: UInt32 = 100, bytes: UInt32 = 1024) {
        errorText = LocalPlayRuntime.sendEcho(count: count, bytes: bytes)
        refresh()
    }

    // MARK: - Headless auto run (diag builds, task-20 Simulator hooks)

    /// Starts the -autoRoomHost / -autoRoomJoin / -autoRoomEcho run once. The
    /// result goes to Documents/LocalPlayAutoResult-<role>.json for the host
    /// side to read back; the page stays on screen for the screenshot.
    private func startAutoRunIfRequested() {
        guard !autoStarted, let request = LocalPlayAutoLaunch.request else { return }
        autoStarted = true
        print("LocalPlayAuto: starting \(request.roleName) run (echo \(request.echoCount))")
        Task { @MainActor in
            switch request.role {
            case .host(let port):
                hostPort = String(port)
                openRoom()
            case .join(let address):
                joinAddress = address
                if request.bindSource != nil {
                    lanRoute.refreshSources()
                    lanRoute.joinBound(address: address,
                                       password: joinPassword,
                                       nickname: nicknameOrDefault())
                } else {
                    joinRoom()
                }
            }

            let roomUp = await waitForRoomUp(seconds: 8)
            var payload: [String: Any] = [
                "role": request.roleName,
                "roomUp": roomUp,
                "echoCount": Int(request.echoCount),
                "startedAt": ISO8601DateFormatter().string(from: Date()),
            ]
            if let bindSource = request.bindSource {
                payload["bindSource"] = bindSource
                payload["wifiSource"] = lanRoute.preferredSource?.address ?? ""
                payload["tcpProbeOK"] = lanRoute.probeOK ?? false
                payload["tcpProbeStatus"] = lanRoute.probeStatus
                payload["lanRouteStatus"] = lanRoute.status
                payload["lanRouteError"] = lanRoute.error ?? ""
            }
            var echoOK = false
            if roomUp && request.echoCount > 0 {
                runEcho(count: request.echoCount)
                echoOK = await waitForEcho(verified: request.echoCount, seconds: request.timeout)
                payload["echoOK"] = echoOK
            } else {
                payload["echoOK"] = request.echoCount == 0
            }
            refresh()
            if let status = coordinator.status {
                payload["state"] = status.state.rawValue
                payload["room"] = status.room?.name ?? ""
                payload["address"] = status.address
                payload["port"] = Int(status.roomPort ?? 0)
                payload["sent"] = Int(status.echo?.sent ?? 0)
                payload["received"] = Int(status.echo?.received ?? 0)
                payload["verified"] = Int(status.echo?.verified ?? 0)
                payload["bytes"] = Int(status.echo?.bytes ?? 0)
                payload["error"] = status.error?.message ?? ""
            }
            payload["endedAt"] = ISO8601DateFormatter().string(from: Date())
            LocalPlayAutoLaunch.writeResult(role: request.role, payload: payload)
            print("LocalPlayAuto: done \(payload)")
        }
    }

    @MainActor
    private func waitForRoomUp(seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            refresh()
            if roomIsUp { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        refresh()
        return roomIsUp
    }

    @MainActor
    private func waitForEcho(verified: UInt32, seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            LocalPlayRuntime.pollEcho()
            refresh()
            if let echo = coordinator.status?.echo, (echo.verified ?? 0) >= verified {
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        LocalPlayRuntime.pollEcho()
        refresh()
        guard let echo = coordinator.status?.echo else { return false }
        return (echo.verified ?? 0) >= verified
    }
}

#endif
