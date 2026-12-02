//
//  TextureDumpSupport.swift
//  3ds2apple
//
//  0.5.0-beta1 texture dump switch (Settings -> Graphics). The runtime dumps a
//  title's textures as Citra/Azahar named PNGs when ZAKURO_DUMP_TEXTURES is set
//  (with ZAKURO_DUMP_SCALE), and the per-texture hash list the desktop texture
//  pack coverage tool reads when ZAKURO_TEXTURE_HASHES is set. Both variables are
//  read once, when the runtime records its first texture, so this is a launch
//  setting applied before the first game load (App.init): a change needs the app
//  relaunched. The dump lands in Documents/dump/textures, visible in the Files
//  app.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum TextureDumpSupport {
    /// The environment pairs configure() wrote, for the launch log.
    private(set) static var appliedEnvironment: [String] = []

    /// Call once from App.init, before the first game load, with the persisted
    /// switch and the app's Documents folder. Creates the dump folder when the
    /// switch is on and puts the two variables into this process's environment;
    /// removes them when it is off. Returns the "NAME=value" pairs applied.
    @discardableResult
    static func configure(documents: URL, enabled: Bool) -> [String] {
        var pairs: [String] = []
        let folder = TextureDump.texturesFolderURL(documents: documents)
        if enabled {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if setenv("ZAKURO_DUMP_TEXTURES", folder.path, 1) == 0 {
                pairs.append("ZAKURO_DUMP_TEXTURES=\(folder.path)")
            }
            // The reference diagnostics page's dump scale: 1 keeps each dumped
            // PNG at the texture's own size (a bigger scale makes HD bags).
            if setenv("ZAKURO_DUMP_SCALE", "1", 1) == 0 {
                pairs.append("ZAKURO_DUMP_SCALE=1")
            }
            let hashes = TextureDump.hashesFileURL(documents: documents)
            if setenv("ZAKURO_TEXTURE_HASHES", hashes.path, 1) == 0 {
                pairs.append("ZAKURO_TEXTURE_HASHES=\(hashes.path)")
            }
        } else {
            unsetenv("ZAKURO_DUMP_TEXTURES")
            unsetenv("ZAKURO_DUMP_SCALE")
            unsetenv("ZAKURO_TEXTURE_HASHES")
        }
        appliedEnvironment = pairs
        return pairs
    }

    /// One line for the launch log and the diagnostics report.
    static var diagnosticsLine: String {
        let pairs = appliedEnvironment
        return pairs.isEmpty ? "off" : pairs.joined(separator: ",")
    }
}
