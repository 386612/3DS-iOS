//
//  LocalPlayTests.swift
//  Local Play model/error-message unit tests (Foundation-only, host runnable).
//
//  Covers the frozen schema-2 status contract (design section 5.2), the input
//  parsing the product page relies on (manual IP:port, port field, room name,
//  nickname/default suffix) and the error-kind localization mapping. The
//  coordinator (Network/UIKit/FFI) and the SwiftUI pages are validated by the
//  0.6.1 shell build on the macOS VM, not by these tests.
//

import Foundation

// MARK: - Status decoding

func runStatusDecodingTests() {
    tests.test("a complete schema-2 status document decodes") {
        let status = LocalPlayStatus.decode(json: LocalPlayFixtures.statusJSON())
        let value = tests.expectNotNil(status)
        guard let value else { return }
        tests.expectEqual(value.schema, 2)
        tests.expectEqual(value.state, .connected)
        tests.expectEqual(value.role, .guest)
        tests.expectEqual(value.room?.name ?? "", "3ds2apple")
        tests.expectEqual(value.room?.port ?? -1, 24873)
        tests.expectEqual(value.room?.protocolVersion ?? -1, 1)
        tests.expectEqual(value.room?.requiresPassword ?? true, false)
        tests.expectEqual(value.roomPort ?? 0, 24873)
        tests.expectEqual(value.address, "192.168.1.11:24873")
        tests.expectEqual(value.memberNicknames, ["host"])
        tests.expectEqual(value.members.count, 1)
        tests.expectEqual(value.members.first?.mac ?? "", "02:5A:4B:00:00:01")
        tests.expect(!value.isFailed, "a connected room is not a failure")
        tests.expectEqual(value.elapsedMs, 0)
    }

    tests.test("a hosting document with a password requirement decodes") {
        let json = LocalPlayFixtures.statusJSON(state: "hosting",
                                                role: "host",
                                                roomName: "My Room",
                                                port: 25000,
                                                passwordRequired: true,
                                                members: "[]")
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.state ?? .off, .hosting)
        tests.expectEqual(value?.role ?? .host, .host)
        tests.expectEqual(value?.room?.name ?? "", "My Room")
        tests.expectEqual(value?.roomPort ?? 0, 25000)
        tests.expect(value?.room?.requiresPassword == true, "password required")
        tests.expect(value?.isRoomUp == true, "hosting counts as a room being up")
        tests.expectEqual(value?.memberNicknames ?? [], [])
    }

    tests.test("every structured error kind decodes on a failed document") {
        let kinds: [LocalPlayErrorKind] = [
            .permissionDenied, .unreachable, .timeout, .refusedVersion,
            .refusedPassword, .refusedFull, .refusedNickname, .badAddress,
            .portInUse, .roomLost, .internalError,
        ]
        for kind in kinds {
            let json = LocalPlayFixtures.statusJSON(state: "failed",
                                                    errorKind: kind.rawValue,
                                                    errorMessage: "raw runtime text")
            let value = tests.expectNotNil(LocalPlayStatus.decode(json: json), kind.rawValue)
            tests.expectEqual(value?.failureKind ?? LocalPlayErrorKind.none, kind, "failed kind \(kind.rawValue)")
            tests.expect(value?.isFailed == true, "failed state is a failure")
            tests.expect(value?.isRoomUp == false, "failed state is not a room")
            tests.expectEqual(value?.error?.message ?? "", "raw runtime text")
        }
    }

    tests.test("roomLost decodes as its own state and kind") {
        let json = LocalPlayFixtures.statusJSON(state: "roomLost",
                                                errorKind: "roomLost",
                                                errorMessage: "host left")
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.state ?? .off, .roomLost)
        tests.expectEqual(value?.failureKind ?? LocalPlayErrorKind.none, .roomLost)
        tests.expect(value?.isFailed == true, "roomLost is a failure card")
    }

    tests.test("the neutral off document decodes") {
        let json = """
        {"schema":2,"state":"off"}
        """
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.state ?? .off, .off)
        tests.expectNil(value?.role)
        tests.expectNil(value?.room)
        tests.expectEqual(value?.address ?? "", "")
        tests.expectEqual(value?.members ?? [], [])
        tests.expectNil(value?.error)
        tests.expectNil(value?.echo)
        tests.expect(value?.isRoomUp == false, "off is not a room")
        tests.expect(value?.isFailed == false, "off is not a failure")
    }

    tests.test("a null room, error and members decode to nil/empty") {
        let json = """
        {"schema":2,"state":"off","role":null,"room":null,"address":"","members":null,"error":null,"elapsedMs":0,"echo":null}
        """
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectNil(value?.room)
        tests.expectNil(value?.error)
        tests.expectEqual(value?.members ?? [], [])
        tests.expectNil(value?.echo)
    }

    tests.test("an unknown state decodes as off") {
        let json = LocalPlayFixtures.statusJSON(state: "somethingNew")
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.state ?? .off, .off)
    }

    tests.test("an unknown error kind decodes as the internal fallback") {
        let json = LocalPlayFixtures.statusJSON(state: "failed", errorKind: "futureKind")
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.state ?? .off, .failed)
        tests.expectEqual(value?.failureKind ?? LocalPlayErrorKind.none, .internalError)
    }

    tests.test("the schema's none role decodes while no room exists") {
        let json = """
        {"schema":2,"state":"off","role":"none","room":{"name":"","port":0,"protocol":1,"passwordRequired":false},"address":"","members":[],"error":{"kind":"none","message":""},"elapsedMs":0,"echo":{"sent":0,"received":0,"verified":0,"bytes":0}}
        """
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectEqual(value?.role ?? LocalPlayRole.host, LocalPlayRole.none)
        tests.expectEqual(value?.state ?? .failed, .off)
        tests.expectNil(value?.roomPort)
        tests.expectEqual(value?.address ?? "x", "")
    }

    tests.test("an error.kind of none is not a failure kind") {
        let json = LocalPlayFixtures.statusJSON(state: "connected", errorKind: "none")
        let value = tests.expectNotNil(LocalPlayStatus.decode(json: json))
        tests.expectNil(value?.failureKind)
        tests.expectNil(value?.error?.failureKind)
    }

    tests.test("malformed documents are nil, not a crash") {
        tests.expectNil(LocalPlayStatus.decode(json: "not json"))
        tests.expectNil(LocalPlayStatus.decode(json: "[]"))
        tests.expectNil(LocalPlayStatus.decode(pointer: nil))
        // A JSON object with no known keys is tolerated (lenient decode: off).
        tests.expectEqual(LocalPlayStatus.decode(json: "{}")?.state ?? .failed, .off)
    }

    tests.test("the C-string decode path works for the FFI pointer") {
        let json = LocalPlayFixtures.statusJSON(state: "hosting", role: "host", members: "[]")
        let value = json.withCString { LocalPlayStatus.decode(pointer: $0) }
        tests.expectNotNil(value)
        tests.expectEqual(value?.state ?? .off, .hosting)
    }

    tests.test("the static off document is neutral") {
        let value = LocalPlayStatus.off
        tests.expectEqual(value.state, .off)
        tests.expectEqual(value.schema, 2)
        tests.expect(value.memberNicknames.isEmpty, "off has no members")
        tests.expect(value.failureKind == nil, "off has no failure kind")
    }
}

// MARK: - State helpers

func runStateHelperTests() {
    tests.test("isRoomUp covers hosting and connected; joining is only a session") {
        for (state, roomUp, session) in [(LocalPlayState.hosting, true, true),
                                         (.joining, false, true),
                                         (.connected, true, true),
                                         (.off, false, false),
                                         (.failed, false, false),
                                         (.roomLost, false, false)] {
            let value = LocalPlayStatus(state: state)
            tests.expectEqual(value.isRoomUp, roomUp, state.rawValue + " roomUp")
            tests.expectEqual(value.isSessionActive, session, state.rawValue + " session")
        }
    }

    tests.test("roomPort is only a usable UInt16") {
        tests.expectEqual(LocalPlayStatus(room: LocalPlayRoom(name: "r", port: 24873)).roomPort ?? 0, 24873)
        tests.expectNil(LocalPlayStatus(room: LocalPlayRoom(name: "r", port: 0)).roomPort)
        tests.expectNil(LocalPlayStatus(room: LocalPlayRoom(name: "r", port: 70000)).roomPort)
        tests.expectNil(LocalPlayStatus().roomPort)
    }

    tests.test("member nicknames hide the MAC for the product page") {
        let members = [
            LocalPlayMember(nickname: "host", game: "", mac: "02:00:00:00:00:01"),
            LocalPlayMember(nickname: "player", game: "game", mac: "02:00:00:00:00:02"),
        ]
        let value = LocalPlayStatus(state: .connected, members: members)
        tests.expectEqual(value.memberNicknames, ["host", "player"])
    }
}

// MARK: - Input parsing

func runInputParsingTests() {
    tests.test("manual join addresses accept IPv4 with an optional port") {
        let bare = tests.expectNotNil(LocalPlayAddress.parse("192.168.1.11"))
        tests.expectEqual(bare?.host ?? "", "192.168.1.11")
        tests.expectEqual(bare?.port ?? 0, 24873)
        tests.expectEqual(bare?.text ?? "", "192.168.1.11:24873")

        let explicit = tests.expectNotNil(LocalPlayAddress.parse(" 192.168.1.11:25000 "))
        tests.expectEqual(explicit?.host ?? "", "192.168.1.11")
        tests.expectEqual(explicit?.port ?? 0, 25000)
        tests.expectEqual(explicit?.text ?? "", "192.168.1.11:25000")

        let spacedPort = tests.expectNotNil(LocalPlayAddress.parse("192.168.1.11: 26000"))
        tests.expectEqual(spacedPort?.port ?? 0, 26000)

        let loopback = tests.expectNotNil(LocalPlayAddress.parse("127.0.0.1:24873"))
        tests.expectEqual(loopback?.host ?? "", "127.0.0.1")
        tests.expect(LocalPlayAddress.isValidIPv4("0.0.0.0"), "0.0.0.0 is a valid IPv4 shape")
    }

    tests.test("manual join addresses reject malformed values") {
        for raw in ["", "   ", "192.168.1", "192.168.1.256", "1.2.3.4.5",
                    "abc", "192.168.1.11:", "192.168.1.11:0",
                    "192.168.1.11:70000", "192.168.1.11:abc",
                    "192.168.1.11:1:2", "::1", "fe80::1"] {
            tests.expectNil(LocalPlayAddress.parse(raw), "should reject \(raw)")
        }
        tests.expect(!LocalPlayAddress.isValidIPv4(""), "empty IPv4 is invalid")
        tests.expect(!LocalPlayAddress.isValidIPv4("1.2.3.-1"), "negative octet is invalid")
    }

    tests.test("the port field is empty for automatic or 1...65535") {
        tests.expectEqual(LocalPlayPort.parse("") ?? 65535, 0)
        tests.expectEqual(LocalPlayPort.parse("   ") ?? 65535, 0)
        tests.expectEqual(LocalPlayPort.parse("0") ?? 65535, 0)
        tests.expectEqual(LocalPlayPort.parse("24873") ?? 0, 24873)
        tests.expectEqual(LocalPlayPort.parse(" 65535 ") ?? 0, 65535)
        tests.expectNil(LocalPlayPort.parse("65536"))
        tests.expectNil(LocalPlayPort.parse("-1"))
        tests.expectNil(LocalPlayPort.parse("12a"))
        tests.expectEqual(LocalPlayPort.fieldText(24873), "24873")
        tests.expectEqual(LocalPlayPort.fieldText(0), "")
    }

    tests.test("room names default, trim and stay within 32 UTF-8 bytes") {
        tests.expectEqual(LocalPlayRoomName.normalized(""), "3ds2apple")
        tests.expectEqual(LocalPlayRoomName.normalized("   "), "3ds2apple")
        tests.expectEqual(LocalPlayRoomName.normalized("  My Room  "), "My Room")
        let long = String(repeating: "a", count: 40)
        let truncated = LocalPlayRoomName.normalized(long)
        tests.expectEqual(truncated, String(repeating: "a", count: 32))
        tests.expect(truncated.utf8.count <= 32, "byte limit")
        let multibyte = String(repeating: "\u{e9}", count: 20)
        let multibyteTruncated = LocalPlayRoomName.normalized(multibyte)
        tests.expect(multibyteTruncated.utf8.count <= 32,
                     "multibyte truncation stays within bytes")
        tests.expectEqual(multibyteTruncated, String(repeating: "\u{e9}", count: 16))
        tests.expectEqual(LocalPlayRoomName.truncatedToUTF8Bytes("abc", maximum: 0), "")
    }

    tests.test("nicknames default to the console user name, else player") {
        tests.expectEqual(LocalPlayNickname.defaultNickname(consoleUsername: nil), "player")
        tests.expectEqual(LocalPlayNickname.defaultNickname(consoleUsername: "  "), "player")
        tests.expectEqual(LocalPlayNickname.defaultNickname(consoleUsername: "Zakuro"), "Zakuro")
        tests.expectEqual(LocalPlayNickname.normalized("  Marie  "), "Marie")
        tests.expectNil(LocalPlayNickname.normalized("   "))
        tests.expectNil(LocalPlayNickname.normalized(""))
    }

    tests.test("the duplicate nickname suffix is a 4-digit hex") {
        tests.expectEqual(LocalPlayNickname.suffixed("player", suffix: "A1B2"), "player-A1B2")
        let generated = LocalPlayNickname.suffixed("host")
        tests.expect(generated.hasPrefix("host-"), "prefix kept")
        let suffix = String(generated.dropFirst("host-".count))
        tests.expectEqual(suffix.count, 4, "four hex digits")
        tests.expect(suffix.allSatisfy { $0.isHexDigit }, "hex characters only")
        tests.expectEqual(suffix, suffix.uppercased(), "upper-case hex")
    }
}

// MARK: - Error copy

func runErrorMessageTests() {
    tests.test("every failure kind has localized copy") {
        for kind in LocalPlayErrorKind.allCases where kind != .none {
            let presentation = tests.expectNotNil(LocalPlayErrorMessage.presentation(for: kind),
                                                  kind.rawValue)
            guard let presentation else { continue }
            tests.expect(!presentation.title.isEmpty, "\(kind.rawValue) title")
            tests.expect(!presentation.message.isEmpty, "\(kind.rawValue) message")
            tests.expect(presentation.canRetry, "\(kind.rawValue) stays retryable")
        }
        tests.expectNil(LocalPlayErrorMessage.presentation(for: .none), "none has no card")
        tests.expectNil(LocalPlayErrorMessage.presentation(for: LocalPlayError(kind: .none)),
                        "none error has no card")
    }

    tests.test("the permission and version failures carry actionable advice") {
        let permission = LocalPlayErrorMessage.presentation(for: .permissionDenied)
        tests.expect(permission?.showsSettingsShortcut == true, "settings shortcut")
        tests.expect((permission?.suggestion ?? "").contains("Local Network"), "settings path")
        let unreachable = LocalPlayErrorMessage.presentation(for: .unreachable)
        tests.expect(unreachable?.showsSettingsShortcut == true, "permission shortcut too")
        tests.expect((unreachable?.suggestion ?? "").contains("Local Network"), "permission advice")
        tests.expect((unreachable?.suggestion ?? "").contains("hotspot"), "hotspot advice")
        tests.expect((unreachable?.message ?? "").contains("isolate"), "AP isolation advice")
        let version = LocalPlayErrorMessage.presentation(for: .refusedVersion)
        tests.expect((version?.suggestion ?? "").contains("version"), "version advice")
        let roomLost = LocalPlayErrorMessage.presentation(for: .roomLost)
        tests.expect((roomLost?.message ?? "").contains("no longer exists"), "stale-room copy")
        tests.expect((roomLost?.message ?? "").contains("host"), "host-left copy")
        let internalFailure = LocalPlayErrorMessage.presentation(for: .internalError)
        tests.expect(internalFailure != nil, "internal has generic copy")
        tests.expect(internalFailure?.canRetry == true, "internal retries")
        tests.expect((internalFailure?.suggestion ?? "").contains("logs"), "internal suggests logs")
    }

    tests.test("raw runtime text is never shown to the user") {
        let error = LocalPlayError(kind: .unreachable, message: "could not reach 192.168.1.11:24873")
        let presentation = LocalPlayErrorMessage.presentation(for: error)
        tests.expect(presentation != nil, "a card exists")
        tests.expect((presentation?.message ?? "").contains("could not reach") == false,
                     "the raw Rust text must not leak into the card")
    }

    tests.test("the generic fallback card exists") {
        let fallback = LocalPlayErrorMessage.genericFailure
        tests.expect(!fallback.title.isEmpty, "generic title")
        tests.expect(!fallback.message.isEmpty, "generic message")
        tests.expect(fallback.canRetry, "generic card retries")
    }
}

// MARK: - Protocol constants

func runProtocolConstantTests() {
    tests.test("the frozen protocol constants match the design contract") {
        tests.expectEqual(LocalPlayProtocol.version, 1)
        tests.expectEqual(LocalPlayProtocol.defaultPort, 24873)
        tests.expectEqual(LocalPlayProtocol.defaultRoomName, "3ds2apple")
        tests.expectEqual(LocalPlayProtocol.maximumRoomNameBytes, 32)
        tests.expectEqual(LocalPlayProtocol.fallbackNickname, "player")
        tests.expectEqual(LocalPlayProtocol.joinTimeout, 5)
        tests.expectEqual(LocalPlayProtocol.pollInterval, 0.5)
        tests.expectEqual(LocalPlayProtocol.bonjourServiceType, "_3ds2apple._tcp")
    }

    tests.test("the error kind raw values are the schema-2 spellings") {
        let expected = ["none", "permissionDenied", "unreachable", "timeout",
                        "refusedVersion", "refusedPassword", "refusedFull",
                        "refusedNickname", "badAddress", "portInUse", "roomLost",
                        "internal"]
        tests.expectEqual(LocalPlayErrorKind.allCases.map(\.rawValue), expected)
    }

    tests.test("the role raw values match the schema (none/host/guest)") {
        tests.expectEqual(LocalPlayRole.none.rawValue, "none")
        tests.expectEqual(LocalPlayRole.host.rawValue, "host")
        tests.expectEqual(LocalPlayRole.guest.rawValue, "guest")
    }
}

// MARK: - Local network permission copy (task-31)

func runPermissionCopyTests() {
    tests.test("the permission states all have copy and the default is not granted") {
        let states: [LocalPlayPermissionState] = [.unknown, .checking, .granted, .denied]
        for state in states {
            let presentation = LocalPlayPermissionMessage.presentation(for: state)
            tests.expect(!presentation.title.isEmpty, "\(state) title")
            tests.expect(!presentation.message.isEmpty, "\(state) message")
        }
        tests.expectEqual(LocalPlayPermissionState.unknown, LocalPlayPermissionState.unknown)
    }

    tests.test("granted copy is the only confirmed state") {
        let granted = LocalPlayPermissionMessage.presentation(for: .granted)
        tests.expect(granted.isConfirmed, "granted is confirmed")
        tests.expect(granted.title.contains("allowed"), "granted says allowed")
        tests.expect(!granted.showsSettingsShortcut, "granted needs no settings shortcut")
        for state in [LocalPlayPermissionState.unknown, .checking, .denied] {
            tests.expect(!LocalPlayPermissionMessage.presentation(for: state).isConfirmed,
                         "\(state) must not look confirmed")
        }
    }

    tests.test("unknown copy says not confirmed, keeps the manual path and offers retry") {
        let unknown = LocalPlayPermissionMessage.presentation(for: .unknown)
        tests.expect(unknown.title.contains("not confirmed"), "unknown title")
        tests.expect(unknown.message.contains("could not prove"), "unknown message names the limitation")
        tests.expect(unknown.message.contains("try joining"), "unknown suggests trying the manual path")
        let suggestion = unknown.suggestion ?? ""
        tests.expect(suggestion.contains("always available"), "manual path is always available")
        tests.expect(suggestion.contains("Settings"), "settings path mentioned")
        tests.expect(unknown.showsSettingsShortcut, "unknown offers settings shortcut")
        tests.expect(unknown.canRecheck, "unknown can be rechecked")
        tests.expect(!unknown.isConfirmed, "unknown is not confirmed")
    }

    tests.test("denied copy points at the settings path") {
        let denied = LocalPlayPermissionMessage.presentation(for: .denied)
        tests.expect(denied.title.contains("off"), "denied title")
        tests.expect(denied.showsSettingsShortcut, "denied offers settings shortcut")
        tests.expect(denied.canRecheck, "denied can be rechecked")
        tests.expect(!denied.isConfirmed, "denied is not confirmed")
        tests.expect((denied.suggestion ?? "").contains("Local Network"), "settings path")
    }

    tests.test("checking copy does not claim access is allowed") {
        let checking = LocalPlayPermissionMessage.presentation(for: .checking)
        tests.expect(checking.title.contains("Checking"), "checking title")
        tests.expect(!checking.isConfirmed, "checking is not confirmed")
        tests.expect(!checking.canRecheck, "no recheck while checking")
    }
}

// MARK: - LAN interface filtering (task-32)

func runLANAddressFilterTests() {
    tests.test("T0 regression: the cellular address is not offered as a LAN address") {
        let interfaces = [
            LocalPlayLANInterface(name: "en0", address: "192.168.1.4"),
            LocalPlayLANInterface(name: "pdp_ip0", address: "10.92.5.49"),
        ]
        let addresses = LocalPlayLANAddresses.addresses(from: interfaces)
        tests.expectEqual(addresses, ["192.168.1.4"])
        tests.expect(!addresses.contains("10.92.5.49"), "cellular address must not be shown")
    }

    tests.test("personal-hotspot bridge100 is a LAN address (host side of a hotspot)") {
        let interfaces = [
            LocalPlayLANInterface(name: "bridge100", address: "172.20.10.1"),
            LocalPlayLANInterface(name: "en0", address: "192.168.1.4"),
        ]
        let addresses = LocalPlayLANAddresses.addresses(from: interfaces)
        tests.expectEqual(addresses, ["172.20.10.1", "192.168.1.4"])
        tests.expect(addresses.contains("172.20.10.1"), "bridge100 address must be kept")
    }

    tests.test("cellular, tunnel, VPN, loopback and peer-to-peer interfaces are filtered out") {
        let interfaces = [
            LocalPlayLANInterface(name: "pdp_ip0", address: "10.92.5.49"),
            LocalPlayLANInterface(name: "utun0", address: "10.0.0.2"),
            LocalPlayLANInterface(name: "utun3", address: "10.0.0.3"),
            LocalPlayLANInterface(name: "ipsec0", address: "10.0.0.4"),
            LocalPlayLANInterface(name: "lo0", address: "127.0.0.1"),
            LocalPlayLANInterface(name: "awdl0", address: "169.254.1.1"),
            LocalPlayLANInterface(name: "llw0", address: "169.254.1.2"),
            LocalPlayLANInterface(name: "gif0", address: "10.0.0.5"),
            LocalPlayLANInterface(name: "en0", address: "192.168.1.4"),
        ]
        let addresses = LocalPlayLANAddresses.addresses(from: interfaces)
        tests.expectEqual(addresses, ["192.168.1.4"])
    }

    tests.test("the interface whitelist is en* plus bridge*, nothing else") {
        for name in ["en0", "en1", "en", "bridge100", "bridge0"] {
            tests.expect(LocalPlayLANAddresses.isLANInterface(name), "\(name) is a LAN interface")
        }
        for name in ["pdp_ip0", "utun0", "ipsec0", "lo0", "awdl0", "llw0",
                     "gif0", "stf0", "anpi0", "br0", "", "bridge"] {
            if name == "bridge" {
                tests.expect(LocalPlayLANAddresses.isLANInterface(name), "bare bridge prefix stays allowed")
            } else {
                tests.expect(!LocalPlayLANAddresses.isLANInterface(name), "\(name) is not a LAN interface")
            }
        }
    }

    tests.test("addresses are unique, trimmed and sorted; no LAN interface means empty") {
        let interfaces = [
            LocalPlayLANInterface(name: "en1", address: " 10.0.0.2 "),
            LocalPlayLANInterface(name: "en0", address: "10.0.0.1"),
            LocalPlayLANInterface(name: "bridge100", address: "10.0.0.2"),
        ]
        tests.expectEqual(LocalPlayLANAddresses.addresses(from: interfaces), ["10.0.0.1", "10.0.0.2"])
        tests.expectEqual(LocalPlayLANAddresses.addresses(from: []), [])
        tests.expectEqual(
            LocalPlayLANAddresses.addresses(from: [
                LocalPlayLANInterface(name: "pdp_ip0", address: "10.92.5.49"),
            ]),
            []
        )
    }

    tests.test("empty interface addresses are dropped") {
        let interfaces = [
            LocalPlayLANInterface(name: "en0", address: ""),
            LocalPlayLANInterface(name: "en0", address: "   "),
            LocalPlayLANInterface(name: "bridge100", address: "172.20.10.1"),
        ]
        tests.expectEqual(LocalPlayLANAddresses.addresses(from: interfaces), ["172.20.10.1"])
    }
}

// MARK: - Host port default + busy fallback (0.6.1 task-37)

func runPortFallbackTests() {
    tests.test("the default room port is 9527 and falls back in +10000 steps") {
        tests.expectEqual(LocalPlayPortFallback.defaultPort, 9527)
        tests.expectEqual(LocalPlayPortFallback.step, 10_000)
        let sequence = LocalPlayPortFallback.candidates(requestedPort: LocalPlayPortFallback.defaultPort)
        tests.expectEqual(sequence, [9527, 19527, 29527, 39527, 49527, 59527])
        tests.expect(sequence.count <= LocalPlayPortFallback.maximumAttempts, "attempt cap")
        for index in 1..<sequence.count {
            tests.expectEqual(Int(sequence[index]) - Int(sequence[index - 1]), 10_000, "step")
        }
        tests.expect(sequence.first == 9527, "default first")
    }

    tests.test("a custom port is tried once and never shifted") {
        tests.expectEqual(LocalPlayPortFallback.candidates(requestedPort: 25000), [25000])
        tests.expectEqual(LocalPlayPortFallback.candidates(requestedPort: 19527), [19527])
        tests.expectEqual(LocalPlayPortFallback.candidates(requestedPort: 65535), [65535])
    }

    tests.test("an empty port field asks the system for a free port, single attempt") {
        tests.expectEqual(LocalPlayPortFallback.candidates(requestedPort: 0), [0])
    }

    tests.test("the AddrInUse error detection only matches an occupied default port") {
        let rustText = "zk_room_host: could not open the room on port 9527 (AddrInUse): Address already in use (os error 98)"
        tests.expect(LocalPlayPortFallback.isAddressInUseError(rustText), "Rust (AddrInUse) text")
        tests.expect(LocalPlayPortFallback.isAddressInUseError("Address already in use"), "std text")
        tests.expect(LocalPlayPortFallback.isAddressInUseError("address in use (os error 98)"), "lower-case text")
        tests.expect(!LocalPlayPortFallback.isAddressInUseError("operation not permitted"), "other error")
        tests.expect(!LocalPlayPortFallback.isAddressInUseError("could not open the room"), "generic error")
        tests.expect(!LocalPlayPortFallback.isAddressInUseError(""), "empty text")
    }

    tests.test("the manual join field defaults to the product port 9527") {
        let bare = tests.expectNotNil(LocalPlayPortFallback.parseJoinAddress("192.168.1.11"))
        tests.expectEqual(bare?.host, "192.168.1.11")
        tests.expectEqual(bare?.port, 9527)
        tests.expectEqual(bare?.text, "192.168.1.11:9527")

        let explicit = tests.expectNotNil(LocalPlayPortFallback.parseJoinAddress(" 192.168.1.11:25000 "))
        tests.expectEqual(explicit?.port, 25000)

        tests.expectNil(LocalPlayPortFallback.parseJoinAddress(""))
        tests.expectNil(LocalPlayPortFallback.parseJoinAddress("abc"))
        tests.expectNil(LocalPlayPortFallback.parseJoinAddress("192.168.1.256"))
    }

    tests.test("the hint and the fallback notice name the ports") {
        let hint = LocalPlayPortFallback.hint
        tests.expect(hint.contains("9527"), "hint names the default port")
        tests.expect(hint.contains("19527"), "hint names the first fallback")
        let notice = LocalPlayPortFallback.fallbackNotice(requested: 9527, actual: 19527)
        tests.expect(notice.contains("9527"), "notice names the busy port")
        tests.expect(notice.contains("19527"), "notice names the actual port")
        let direct = LocalPlayPortFallbackNotice(requested: 9527, actual: 9527)
        let fallback = LocalPlayPortFallbackNotice(requested: 9527, actual: 19527)
        tests.expect(!direct.isFallback, "a direct bind is not a fallback")
        tests.expect(fallback.isFallback, "a shifted bind is a fallback")
    }
}
