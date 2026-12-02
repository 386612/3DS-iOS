//
//  TexturePack.swift
//  3ds2apple macOS launcher
//
//  Optional Citra/Azahar PNG texture packs. This mirrors the Windows/Linux
//  validator in ThreeDsTwoApple.Launcher.Core: a folder of PNGs named
//  tex1_<w>x<h>_<hash>_<format>, optionally a pack.json with options/textures,
//  stored per game under the portable workspace and pushed to
//  Documents/data/<TITLEID>/mods/<TITLEID>/textures by PushPlanner.
//
//  Only PNG + pack.json are stored. DDS/KTX and normal maps are ignored with a
//  warning; the pinned iOS runtime reads colour PNGs only. Nothing is bundled
//  into the signed IPA and no texture is ever committed to git.
//

import Foundation
import CryptoKit

struct TexturePackInfo: Equatable {
    var name: String
    var pngFiles: Int
    var bytes: Int64
    var sha256: String
    /// Absolute pack directory inside out/launcher-textures/<TITLEID>.
    var directory: String
    /// Coverage diagnostics (T-D2): pack-side facts, optionally merged with the
    /// runtime schema-1 report. Additive and UI-only; the GameInfo schema is unchanged.
    var coverage: TexturePackCoverage? = nil
}

struct TexturePackFile: Equatable {
    var relativePath: String
    var localPath: String
    var bytes: Int64
    var sha256: String
    var isManifest: Bool
}

struct TexturePackManifest: Equatable {
    var info: TexturePackInfo
    var files: [TexturePackFile]
    var warnings: [String]
}

/// Coverage diagnostics for one pack (T-D2). Mirrors the launcher C# report and the
/// runtime schema-1 contract in ios/zakuro-ios/docs/texture-coverage.md.
struct TexturePackCoverage: Equatable {
    var schema: Int = 1
    var packPath: String = ""
    var pictures: Int = 0
    var duplicateFiles: Int = 0
    var otherFormatFiles: Int = 0
    var oversizePictures: Int = 0
    var flippedPictures: Int = 0
    var mappedMissingFiles: Int = 0
    var hasPackJson: Bool = false
    var runtime: Bool = false
    var lookups: Int = 0
    var matched: Int = 0
    var missed: Int = 0
    var missedShape: Int = 0
    var missedFormat: Int = 0
    var missedHdA4FontAtlas: Int = 0
    var missedTooBig: Int = 0
    var missedNoPicture: Int = 0
    var requestedPictures: Int = 0
    var usedPictures: Int = 0
    var skippedHdA4FontAtlas: Int = 0
    /// healthy / warning / error (shared with the C# launcher + QA scripts).
    var health: String = "healthy"
    var issues: [String] = []

    var coveragePercent: Double { lookups <= 0 ? 0 : (Double(matched) * 1000 / Double(lookups)).rounded() / 10 }
    var mappingCoveragePercent: Double { requestedPictures <= 0 ? 0 : (Double(usedPictures) * 1000 / Double(requestedPictures)).rounded() / 10 }
}

/// Pack-side coverage analysis + the runtime schema-1 report parser (report-only; it
/// never changes which picture replaces which texture).
enum TexturePackCoverageService {
    static let healthy = "healthy"
    static let warning = "warning"
    static let error = "error"

    /// Analyze the stored pack files (pack-side half). flipPngFiles and mappedNames
    /// come from pack.json; files are the stored PNG/manifest entries.
    static func analyze(directory: URL, files: [TexturePackFile], flipPngFiles: Bool, mappedNames: Set<String>) -> TexturePackCoverage {
        var coverage = TexturePackCoverage(packPath: directory.path)
        let manager = FileManager.default
        if let enumerator = manager.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let lower = url.lastPathComponent.lowercased()
                if lower.hasSuffix(".dds") || lower.hasSuffix(".ktx") || lower.hasSuffix(".ktx2") {
                    coverage.otherFormatFiles += 1
                }
            }
        }
        var hashes = Set<String>()
        var pictureNames = Set<String>()
        var pngCount = 0
        for file in files where !file.isManifest {
            let name = (file.relativePath as NSString).lastPathComponent
            if name == TexturePackService.manifestName || TexturePackService.isNormalMapPath(file.relativePath) { continue }
            pngCount += 1
            if let info = TexturePackService.tex1Info(name) {
                hashes.insert(info.hash.lowercased())
                if info.width > 8192 || info.height > 8192 { coverage.oversizePictures += 1 }
            } else {
                pictureNames.insert(name)
            }
        }
        coverage.pictures = hashes.count + pictureNames.count
        coverage.duplicateFiles = max(0, pngCount - coverage.pictures)
        coverage.flippedPictures = flipPngFiles ? coverage.pictures : 0
        coverage.hasPackJson = files.contains { $0.isManifest }
        let existingNames = Set(files.map { ($0.relativePath as NSString).lastPathComponent })
        for mapped in mappedNames where !existingNames.contains(mapped) {
            coverage.mappedMissingFiles += 1
        }
        if coverage.pictures > 0 {
            if coverage.duplicateFiles > 0 { coverage.issues.append("duplicate-hash") }
            if coverage.otherFormatFiles > 0 { coverage.issues.append("other-format") }
            if coverage.oversizePictures > 0 { coverage.issues.append("oversize") }
            if coverage.mappedMissingFiles > 0 { coverage.issues.append("mapping-missing") }
            if !coverage.hasPackJson { coverage.issues.append("no-pack-json") }
        } else {
            coverage.issues.append("pack-missing")
            coverage.health = error
            return coverage
        }
        recomputePackHealth(&coverage)
        return coverage
    }

    /// Parse the runtime schema-1 report; nil when the file is malformed or the schema is unknown.
    static func parseRuntimeReport(_ text: String) -> TexturePackCoverage? {
        var values: [String: String] = [:]
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        guard let schemaText = values["schema"], let schema = Int(schemaText), schema == 1 else { return nil }
        var coverage = TexturePackCoverage(schema: schema, runtime: true)
        coverage.packPath = values["pack"] ?? ""
        let numeric: [(String, WritableKeyPath<TexturePackCoverage, Int>)] = [
            ("pictures", \.pictures), ("lookups", \.lookups), ("matched", \.matched), ("missed", \.missed),
            ("missed_shape", \.missedShape), ("missed_format", \.missedFormat),
            ("missed_hd_a4_font_atlas", \.missedHdA4FontAtlas), ("missed_too_big", \.missedTooBig),
            ("missed_no_picture", \.missedNoPicture), ("requested_pictures", \.requestedPictures),
            ("used_pictures", \.usedPictures), ("skipped_hd_a4_font_atlas", \.skippedHdA4FontAtlas),
            ("duplicate_files", \.duplicateFiles), ("other_format_files", \.otherFormatFiles),
            ("oversize_pictures", \.oversizePictures), ("flipped_pictures", \.flippedPictures),
        ]
        for (field, keyPath) in numeric {
            guard let raw = values[field] else { continue }
            guard let number = Int(raw), number >= 0 else { return nil }
            coverage[keyPath: keyPath] = number
        }
        if values["lookups"] == nil { return nil }
        if values["missed"] == nil && coverage.lookups > 0 {
            coverage.missed = max(0, coverage.lookups - coverage.matched)
        }
        recomputeRuntimeHealth(&coverage)
        return coverage
    }

    /// Fold a runtime report into the pack-side report (runtime numbers win).
    static func merge(pack: TexturePackCoverage, runtime: TexturePackCoverage) -> TexturePackCoverage {
        var merged = runtime
        merged.packPath = pack.packPath
        merged.runtime = true
        merged.health = pack.health
        recomputeRuntimeHealth(&merged)
        return merged
    }

    private static func recomputePackHealth(_ coverage: inout TexturePackCoverage) {
        coverage.health = healthy
        if coverage.pictures <= 0 {
            coverage.health = error
            return
        }
        if coverage.duplicateFiles > 0 || coverage.otherFormatFiles > 0 || coverage.oversizePictures > 0
            || coverage.mappedMissingFiles > 0 {
            coverage.health = warning
        }
    }

    private static func recomputeRuntimeHealth(_ coverage: inout TexturePackCoverage) {
        if coverage.lookups <= 0 {
            coverage.health = coverage.health == error ? error : warning
            if !coverage.issues.contains("runtime-empty") { coverage.issues.append("runtime-empty") }
            return
        }
        if coverage.matched == 0 {
            coverage.health = error
            coverage.issues.append("runtime-error")
            return
        }
        coverage.health = healthy
        if coverage.coveragePercent < 75 || coverage.missedShape > 0 || coverage.missedFormat > 0 || coverage.missedTooBig > 0
            || coverage.duplicateFiles > 0 || coverage.otherFormatFiles > 0 || coverage.oversizePictures > 0 {
            coverage.health = warning
        }
        for (count, issue) in [(coverage.missedShape, "miss-shape"), (coverage.missedFormat, "miss-format"),
                               (coverage.missedHdA4FontAtlas, "miss-hd-a4-font-atlas"),
                               (coverage.missedTooBig, "miss-too-big"), (coverage.missedNoPicture, "miss-no-picture")]
        where count > 0 && !coverage.issues.contains(issue) {
            coverage.issues.append(issue)
        }
    }
}

enum TexturePackService {
    static let rootDirectoryName = "launcher-textures"
    static let manifestName = "pack.json"
    static let maxFiles = 10000
    static let maxBytes: Int64 = 8 * 1024 * 1024 * 1024
    static let maxFileBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let maxPngDimension = 8192
    static let maxManifestBytes: Int64 = 1024 * 1024

    static func root(outRoot: URL) -> URL {
        outRoot.appendingPathComponent(rootDirectoryName, isDirectory: true)
    }

    static func directory(outRoot: URL, titleID: String) -> URL {
        root(outRoot: outRoot).appendingPathComponent(titleID.uppercased(), isDirectory: true)
    }

    /// Read/validate the stored pack, or nil when none is imported.
    static func scan(outRoot: URL, titleID: String) -> TexturePackManifest? {
        let directory = self.directory(outRoot: outRoot, titleID: titleID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        return try? validate(directory: directory, fallbackName: titleID.uppercased())
    }

    /// Validate one stored/imported directory; throws a launcher failure with a stable code.
    static func validate(directory: URL, fallbackName: String) throws -> TexturePackManifest {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else {
            throw failure("texture_pack_directory_missing", "The texture pack directory does not exist.")
        }
        var warnings: [String] = []
        var paths: [(relative: String, full: URL)] = []
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw failure("texture_pack_directory_missing", "Could not read the texture pack directory.")
        }
        var totalFiles = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            totalFiles += 1
            if totalFiles > maxFiles {
                throw failure("texture_pack_too_many_files", "The texture pack contains too many files.")
            }
            let relative = try relativePath(base: directory, file: url)
            let name = (relative as NSString).lastPathComponent
            if name == ".DS_Store" || relative.split(separator: "/").contains(where: { $0 == "__MACOSX" }) {
                warnings.append("ignored OS metadata file: " + relative)
                continue
            }
            if (values.fileSize ?? 0) > maxFileBytes {
                throw failure("texture_pack_file_too_large", "Texture pack file is too large: " + relative)
            }
            paths.append((relative, url))
        }
        paths.sort { $0.relative < $1.relative }

        let manifestPath = paths
            .filter { ($0.relative as NSString).lastPathComponent == manifestName }
            .sorted { depth($0.relative) < depth($1.relative) || (depth($0.relative) == depth($1.relative) && $0.relative < $1.relative) }
            .first
        let config = try manifestPath.map { try parsePackJSON($0.full, warnings: &warnings) } ?? PackJSONConfig.empty

        var files: [TexturePackFile] = []
        var pngFiles = 0
        var totalBytes: Int64 = 0
        for path in paths {
            let name = (path.relative as NSString).lastPathComponent
            if name == manifestName {
                // Kept and pushed so the runtime can find its options/textures map.
            } else if isNormalMap(path.relative) {
                warnings.append("ignored normal-map texture (only colour PNGs are supported): " + path.relative)
                continue
            } else if !isSupportedPngName(name, mappedNames: config.mappedNames) {
                throw failure("texture_pack_invalid_png_name",
                    "PNG name does not match tex1_<width>x<height>_<hash>_<format>.png and is not mapped by pack.json: " + path.relative)
            } else {
                let size = try pngSize(path.full)
                if size.width <= 0 || size.height <= 0 || size.width > maxPngDimension || size.height > maxPngDimension {
                    throw failure("texture_pack_png_too_large", "PNG is outside the supported size range: " + path.relative)
                }
                pngFiles += 1
            }
            guard let bytes = FileProbe.size(path.full.path) else {
                throw failure("texture_pack_file_unreadable", "Could not read " + path.relative)
            }
            totalBytes += bytes
            if totalBytes > maxBytes {
                throw failure("texture_pack_too_large", "The texture pack exceeds the size limit.")
            }
            guard let sha = FileProbe.sha256(ofFile: path.full.path) else {
                throw failure("texture_pack_file_unreadable", "Could not hash " + path.relative)
            }
            files.append(TexturePackFile(
                relativePath: path.relative,
                localPath: path.full.path,
                bytes: bytes,
                sha256: sha,
                isManifest: name == manifestName
            ))
        }
        guard pngFiles > 0 else {
            throw failure("texture_pack_no_png",
                "The texture pack contains no usable PNG textures. A pack needs at least one colour PNG (DDS/KTX and normal maps are not supported).")
        }
        let digest = packageSHA(files)
        let source = config.name ?? fallbackName
        let name = sanitizeName(source)
        var info = TexturePackInfo(name: name, pngFiles: pngFiles, bytes: totalBytes, sha256: digest, directory: directory.path)
        let coverage = TexturePackCoverageService.analyze(
            directory: directory,
            files: files,
            flipPngFiles: config.flipPngFiles,
            mappedNames: config.mappedNames
        )
        info.coverage = coverage
        for issue in coverage.issues {
            warnings.append("texture coverage: " + issue)
        }
        return TexturePackManifest(info: info, files: files, warnings: warnings)
    }

    /// Copy/validate a folder or a .zip into out/launcher-textures/<TITLEID>.
    static func importPack(outRoot: URL, titleID: String, sourcePath: String) throws -> TexturePackManifest {
        let manager = FileManager.default
        let source = URL(fileURLWithPath: sourcePath)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw failure("texture_pack_source_missing", "The texture pack source does not exist: " + sourcePath)
        }
        let isZip = !isDirectory.boolValue && source.pathExtension.lowercased() == "zip"
        if !isDirectory.boolValue && !isZip {
            throw failure("texture_pack_source_unsupported", "Choose a texture pack folder or a .zip file.")
        }
        let packsRoot = root(outRoot: outRoot)
        try manager.createDirectory(at: packsRoot, withIntermediateDirectories: true)
        let temp = packsRoot.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        var warnings: [String] = []
        do {
            if isDirectory.boolValue {
                try copyFolder(source, to: temp, warnings: &warnings)
            } else {
                try extractZip(source, to: temp, warnings: &warnings)
            }
            let fallback = isDirectory.boolValue
                ? source.lastPathComponent
                : source.deletingPathExtension().lastPathComponent
            var manifest = try validate(directory: temp, fallbackName: fallback)
            warnings.append(contentsOf: manifest.warnings)
            let destination = directory(outRoot: outRoot, titleID: titleID)
            try replaceDirectory(temp, destination)
            manifest.info.directory = destination.path
            manifest.info.name = manifest.info.name.isEmpty ? sanitizeName(fallback) : manifest.info.name
            manifest.warnings = warnings
            return manifest
        } catch {
            try? manager.removeItem(at: temp)
            throw error
        }
    }

    static func remove(outRoot: URL, titleID: String) {
        try? FileManager.default.removeItem(at: directory(outRoot: outRoot, titleID: titleID))
    }

    // MARK: - file names/PNG

    static func isSupportedPngName(_ fileName: String, mappedNames: Set<String>?) -> Bool {
        let name = (fileName as NSString).lastPathComponent
        if isNormalMap(name) || !name.lowercased().hasSuffix(".png") {
            return false
        }
        let parts = name.split(separator: ".")
        guard parts.count == 2 || parts.count == 3 else { return false }
        return tex1NameIsValid(String(parts[0])) || (mappedNames?.contains(name) ?? false)
    }

    /// Parsed tex1_<w>x<h>_<hash>_<format> name (coverage analysis only).
    struct Tex1NameInfo {
        var width: Int
        var height: Int
        var hash: String
        var format: Int
    }

    static func tex1Info(_ fileName: String) -> Tex1NameInfo? {
        let base = ((fileName as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let expression = try? NSRegularExpression(
            pattern: #"^tex1_([0-9]+)x([0-9]+)_(?:0[xX])?([0-9A-Fa-f]{1,16})_([0-9]+)"#
        ) else { return nil }
        let range = NSRange(base.startIndex..<base.endIndex, in: base)
        guard let match = expression.firstMatch(in: base, range: range), match.numberOfRanges >= 5 else { return nil }
        func group(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: base) else { return nil }
            return String(base[range])
        }
        guard let widthText = group(1), let heightText = group(2), let hash = group(3), let formatText = group(4),
              let width = Int(widthText), let height = Int(heightText), let format = Int(formatText) else { return nil }
        return Tex1NameInfo(width: width, height: height, hash: hash, format: format)
    }

    /// Public normal-map check used by the coverage analyzer.
    static func isNormalMapPath(_ path: String) -> Bool { isNormalMap(path) }

    static func tex1NameIsValid(_ base: String) -> Bool {
        guard base.hasPrefix("tex1_") else { return false }
        guard let expression = try? NSRegularExpression(
            pattern: #"^tex1_[0-9]+x[0-9]+_(?:0[xX])?[0-9A-Fa-f]{1,16}_[0-9]+"#
        ) else { return false }
        let range = NSRange(base.startIndex..<base.endIndex, in: base)
        return expression.firstMatch(in: base, range: range) != nil
    }

    private static func isNormalMap(_ path: String) -> Bool {
        let parts = (path as NSString).lastPathComponent.split(separator: ".")
        return parts.count == 3 && parts[1].lowercased() == "norm"
    }

    private static func pngSize(_ url: URL) throws -> (width: Int, height: Int) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw failure("texture_pack_invalid_png", "Could not read PNG: " + url.lastPathComponent)
        }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 24)
        guard header.count == 24 else {
            throw failure("texture_pack_invalid_png", "PNG is too short: " + url.lastPathComponent)
        }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(header.prefix(8)) == signature,
              header[12] == 0x49, header[13] == 0x48, header[14] == 0x44, header[15] == 0x52 else {
            throw failure("texture_pack_invalid_png", "Not a valid PNG: " + url.lastPathComponent)
        }
        let width = Int(header[16]) << 24 | Int(header[17]) << 16 | Int(header[18]) << 8 | Int(header[19])
        let height = Int(header[20]) << 24 | Int(header[21]) << 16 | Int(header[22]) << 8 | Int(header[23])
        return (width, height)
    }

    // MARK: - pack.json

    private struct PackJSONConfig {
        var name: String?
        var mappedNames: Set<String>
        var flipPngFiles: Bool
        static let empty = PackJSONConfig(name: nil, mappedNames: [], flipPngFiles: false)
    }

    private static func parsePackJSON(_ url: URL, warnings: inout [String]) throws -> PackJSONConfig {
        guard let size = FileProbe.size(url.path), size <= maxManifestBytes else {
            throw failure("texture_pack_manifest_too_large", "pack.json is too large.")
        }
        guard var text = try? String(contentsOf: url, encoding: .utf8) else {
            throw failure("texture_pack_manifest_unreadable", "Could not read pack.json.")
        }
        if text.hasPrefix("﻿") { text.removeFirst() }
        text = stripJSONComments(text)
        guard let data = text.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw failure("texture_pack_manifest_invalid", "pack.json is not valid JSON.")
        }
        var name: String?
        if let value = root["name"] {
            if let string = value as? String {
                name = string.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                warnings.append("pack.json name is not a string; using the source name")
            }
        }
        var flipPngFiles = false
        if let options = root["options"] {
            guard let object = options as? [String: Any] else {
                throw failure("texture_pack_manifest_invalid", "pack.json options must be an object.")
            }
            for key in ["use_new_hash", "flip_png_files"] where object[key] != nil {
                if !(object[key] is Bool) {
                    throw failure("texture_pack_manifest_invalid", "pack.json option " + key + " must be true or false.")
                }
            }
            if let flip = object["flip_png_files"] as? Bool { flipPngFiles = flip }
        }
        var mappedNames = Set<String>()
        if let textures = root["textures"] {
            guard let object = textures as? [String: Any] else {
                throw failure("texture_pack_manifest_invalid", "pack.json textures must be an object.")
            }
            for (key, value) in object {
                guard leadingHex(key) != nil else {
                    warnings.append("pack.json textures key is not a hash: " + key)
                    continue
                }
                let names: [String]
                if let string = value as? String {
                    names = [string]
                } else if let array = value as? [Any] {
                    names = array.compactMap { $0 as? String }
                    if names.count != array.count {
                        warnings.append("pack.json textures value is not a string for " + key)
                    }
                } else {
                    warnings.append("pack.json textures value is not a file name for " + key)
                    continue
                }
                for file in names {
                    let base = (file.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
                    if base.isEmpty || base == "." || base == ".." {
                        warnings.append("pack.json maps an unsafe file name: " + file)
                        continue
                    }
                    mappedNames.insert(base)
                }
            }
        }
        return PackJSONConfig(name: name, mappedNames: mappedNames, flipPngFiles: flipPngFiles)
    }

    private static func leadingHex(_ text: String) -> UInt64? {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("0x") { value.removeFirst(2) }
        guard !value.isEmpty, value.count <= 16, value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt64(value, radix: 16)
    }

    /// JSON with // and /* */ comments removed (Citra allows them in pack.json).
    private static func stripJSONComments(_ text: String) -> String {
        var output = ""
        var index = text.startIndex
        var inString = false
        var escaped = false
        while index < text.endIndex {
            let character = text[index]
            if inString {
                output.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index = text.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                output.append(character)
                index = text.index(after: index)
                continue
            }
            if character == "/", text.index(after: index) < text.endIndex {
                let next = text[text.index(after: index)]
                if next == "/" {
                    index = text.index(after: index)
                    while index < text.endIndex && text[index] != "\n" { index = text.index(after: index) }
                    continue
                }
                if next == "*" {
                    index = text.index(after: index)
                    var last: Character = " "
                    while index < text.endIndex {
                        let current = text[index]
                        index = text.index(after: index)
                        if last == "*" && current == "/" { break }
                        last = current
                    }
                    output.append(" ")
                    continue
                }
            }
            output.append(character)
            index = text.index(after: index)
        }
        return output
    }

    // MARK: - copy/extract

    private static func copyFolder(_ source: URL, to destination: URL, warnings: inout [String]) throws {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw failure("texture_pack_source_missing", "Could not read the texture pack folder.")
        }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let relative = try relativePath(base: source, file: url)
            let name = (relative as NSString).lastPathComponent
            if !shouldStore(name: name, relative: relative, warnings: &warnings) { continue }
            if (values.fileSize ?? 0) > maxFileBytes {
                throw failure("texture_pack_file_too_large", "Texture pack file is too large: " + relative)
            }
            let target = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: url, to: target)
        }
    }

    private static func extractZip(_ source: URL, to destination: URL, warnings: inout [String]) throws {
        let entries = try unzipEntries(source)
        guard entries.count <= maxFiles else {
            throw failure("texture_pack_too_many_files", "The texture pack zip contains too many entries.")
        }
        var seen = Set<String>()
        for entry in entries {
            if entry.hasSuffix("/") { continue }
            let relative = try normalizeRelative(entry)
            if seen.contains(relative.lowercased()) {
                throw failure("texture_pack_duplicate_path", "The zip contains the same path twice: " + relative)
            }
            seen.insert(relative.lowercased())
            let name = (relative as NSString).lastPathComponent
            if relative.split(separator: "/").contains(where: { $0 == "__MACOSX" }) || name == ".DS_Store" { continue }
            _ = shouldStore(name: name, relative: relative, warnings: &warnings)
        }
        let extractRoot = destination.deletingLastPathComponent()
            .appendingPathComponent(".extract-" + UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: extractRoot) }
        try unzip(source, into: extractRoot)
        guard let enumerator = manager.enumerator(
            at: extractRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw failure("texture_pack_source_missing", "Could not read the extracted texture pack.")
        }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let relative = try relativePath(base: extractRoot, file: url)
            let name = (relative as NSString).lastPathComponent
            if !shouldStore(name: name, relative: relative, warnings: &warnings) { continue }
            if (values.fileSize ?? 0) > maxFileBytes {
                throw failure("texture_pack_file_too_large", "Texture pack file is too large: " + relative)
            }
            let target = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: url, to: target)
        }
    }

    private static func unzipEntries(_ zip: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", zip.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch {
            throw failure("texture_pack_source_unreadable", "unzip could not run: " + error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw failure("texture_pack_source_unreadable", "The zip could not be read.")
        }
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    private static func unzip(_ zip: URL, into root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", "-o", zip.path, "-d", root.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
            throw failure("texture_pack_source_unreadable", "unzip could not run: " + error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw failure("texture_pack_source_unreadable", "The zip could not be extracted: " + String(output.suffix(200)))
        }
    }

    private static func shouldStore(name: String, relative: String, warnings: inout [String]) -> Bool {
        if name == manifestName { return true }
        if !name.lowercased().hasSuffix(".png") {
            warnings.append("ignored unsupported file (only PNG + pack.json are stored): " + relative)
            return false
        }
        if isNormalMap(relative) {
            warnings.append("ignored normal-map texture (only colour PNGs are supported): " + relative)
            return false
        }
        return true
    }

    // MARK: - paths/hash

    private static func relativePath(base: URL, file: URL) throws -> String {
        let basePath = base.standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        guard filePath.hasPrefix(basePath + "/") else {
            throw failure("texture_pack_unsafe_path", "Unsafe texture pack path: " + file.path)
        }
        return try normalizeRelative(String(filePath.dropFirst(basePath.count + 1)))
    }

    static func normalizeRelative(_ path: String) throws -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty, !normalized.hasPrefix("/"), !normalized.contains(":") else {
            throw failure("texture_pack_unsafe_path", "Unsafe texture pack path: " + path)
        }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        var result: [String] = []
        for part in parts {
            if part.isEmpty || part == "." {
                continue
            }
            if part == ".." {
                throw failure("texture_pack_unsafe_path", "Unsafe texture pack path: " + path)
            }
            if part.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || $0 == ":" || $0 == "\\" }) {
                throw failure("texture_pack_unsafe_path", "Unsafe texture pack path: " + path)
            }
            result.append(String(part))
        }
        guard !result.isEmpty else {
            throw failure("texture_pack_unsafe_path", "Unsafe texture pack path: " + path)
        }
        return result.joined(separator: "/")
    }

    private static func depth(_ path: String) -> Int {
        path.split(separator: "/").count
    }

    private static func packageSHA(_ files: [TexturePackFile]) -> String {
        var hasher = SHA256()
        for file in files {
            hasher.update(data: Data((file.relativePath + "\0" + file.sha256 + "\0" + String(file.bytes) + "\n").utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitizeName(_ value: String) -> String {
        var name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count > 120 { name = String(name.prefix(120)) }
        if name.isEmpty || name.contains(where: { $0.isNewline }) { return "Texture pack" }
        return name
    }

    private static func replaceDirectory(_ source: URL, _ destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = destination.path + ".old-" + UUID().uuidString
        let hadDestination = manager.fileExists(atPath: destination.path)
        if hadDestination { try manager.moveItem(atPath: destination.path, toPath: backup) }
        do {
            try manager.moveItem(atPath: source.path, toPath: destination.path)
        } catch {
            if hadDestination && !manager.fileExists(atPath: destination.path) && manager.fileExists(atPath: backup) {
                try? manager.moveItem(atPath: backup, toPath: destination.path)
            }
            throw error
        }
        try? manager.removeItem(atPath: backup)
    }

    private static func failure(_ code: String, _ message: String) -> LauncherFailure {
        LauncherFailure(code: code, message: message, hint: "", detail: nil, exitCode: nil)
    }
}
