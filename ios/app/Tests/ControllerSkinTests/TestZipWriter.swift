//
//  TestZipWriter.swift
//  ControllerSkin unit tests
//
//  A small ZIP writer for the malicious-archive tests: stored or deflated
//  entries, with overrides for the flags/method/sizes/CRC so a test can build
//  exactly the broken or hostile archive it wants to check. No third-party
//  archive tool is involved and nothing here ships in the app.
//

import Compression
import Foundation

struct TestZipEntry {
    var name: String
    var data: Data
    var flags: UInt16 = 0
    var method: UInt16 = 0
    /// Overrides the bytes written to the file body (for example deflated data).
    var storedPayload: Data? = nil
    var declaredUncompressedSize: UInt32? = nil
    var declaredCRC: UInt32? = nil
}

enum TestZipWriter {
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            var value = crc ^ UInt32(byte)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            crc = value
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Raw DEFLATE, the format ZIP method 8 stores (Apple's Compression
    /// framework decodes the same stream).
    static func deflate(_ data: Data) -> Data? {
        var output = Data(count: max(data.count + 64, 64))
        let written: Int = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(destinationBase,
                                                 destination.count,
                                                 sourceBase,
                                                 data.count,
                                                 nil,
                                                 COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    static func archive(_ entries: [TestZipEntry]) -> Data {
        var data = Data()
        var central = Data()
        var offsets: [UInt32] = []
        for entry in entries {
            let payload = entry.storedPayload ?? entry.data
            let crc = entry.declaredCRC ?? crc32(entry.data)
            let uncompressedSize = entry.declaredUncompressedSize ?? UInt32(entry.data.count)
            let nameData = Data(entry.name.utf8)
            offsets.append(UInt32(data.count))
            appendUInt32(&data, 0x0403_4B50)
            appendUInt16(&data, 20)
            appendUInt16(&data, entry.flags)
            appendUInt16(&data, entry.method)
            appendUInt16(&data, 0)
            appendUInt16(&data, 0)
            appendUInt32(&data, crc)
            appendUInt32(&data, UInt32(payload.count))
            appendUInt32(&data, uncompressedSize)
            appendUInt16(&data, UInt16(nameData.count))
            appendUInt16(&data, 0)
            data.append(nameData)
            data.append(payload)
        }
        let centralOffset = UInt32(data.count)
        for (index, entry) in entries.enumerated() {
            let payload = entry.storedPayload ?? entry.data
            let crc = entry.declaredCRC ?? crc32(entry.data)
            let uncompressedSize = entry.declaredUncompressedSize ?? UInt32(entry.data.count)
            let nameData = Data(entry.name.utf8)
            appendUInt32(&central, 0x0201_4B50)
            appendUInt16(&central, 20)
            appendUInt16(&central, 20)
            appendUInt16(&central, entry.flags)
            appendUInt16(&central, entry.method)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt32(&central, crc)
            appendUInt32(&central, UInt32(payload.count))
            appendUInt32(&central, uncompressedSize)
            appendUInt16(&central, UInt16(nameData.count))
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt32(&central, 0)
            appendUInt32(&central, offsets[index])
            central.append(nameData)
        }
        data.append(central)
        appendUInt32(&data, 0x0605_4B50)
        appendUInt16(&data, 0)
        appendUInt16(&data, 0)
        appendUInt16(&data, UInt16(entries.count))
        appendUInt16(&data, UInt16(entries.count))
        appendUInt32(&data, UInt32(central.count))
        appendUInt32(&data, centralOffset)
        appendUInt16(&data, 0)
        return data
    }

    static func write(_ entries: [TestZipEntry], to url: URL) throws {
        try archive(entries).write(to: url, options: [])
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
