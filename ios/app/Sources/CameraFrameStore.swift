//
//  CameraFrameStore.swift
//  3ds2apple
//
//  0.5.0-beta1 camera settings: the three emulated cameras (inner, outer left,
//  outer right) can each see its own still picture chosen from the photo library
//  ("Picture") or a blank frame ("Blank"). A real camera device is not
//  implemented.
//
//  Each chosen picture is copied into Documents/Camera/<camera>.png, visible in
//  the Files app. Before a game loads the app decodes every Picture camera to an
//  RGBA8 frame, applies that camera's flip (App side) and hands it to the
//  runtime with zk_set_camera_frame(camera, ...) (the runtime copies the bytes);
//  Blank cameras are cleared with zk_clear_camera_frame(camera). Unset cameras
//  see a black frame.
//
//  Decoding happens on the main thread and is cached until the file or the flip
//  changes. Pictures are reduced to at most CameraFrameStore.maximumDimension on
//  the longer side (the runtime accepts up to 4096 per side and 32 MiB).
//

import Foundation
import UIKit

/// One decoded camera picture: RGBA8, row 0 first.
struct CameraRGBAFrame: Equatable {
    let data: Data
    let width: Int
    let height: Int
}

final class CameraFrameStore {
    static let shared = CameraFrameStore()

    static let folderName = "Camera"
    /// Longer side cap: a 1024x1024 RGBA picture is 4 MiB, well inside the
    /// runtime's 32 MiB / 4096-pixel limits, and games only see the 3DS camera's
    /// own resolution anyway.
    static let maximumDimension = 1024

    private struct CachedFrame {
        let frame: CameraRGBAFrame
        let modified: Date
        let flip: CameraFlip
    }

    private var cache: [CameraSlot: CachedFrame] = [:]

    private init() {}

    static func folderURL(documents: URL) -> URL {
        documents.appendingPathComponent(folderName, isDirectory: true)
    }

    static func fileURL(slot: CameraSlot, documents: URL) -> URL {
        folderURL(documents: documents)
            .appendingPathComponent(slot.pictureFileName, isDirectory: false)
    }

    /// Whether this camera has a picture file (the Settings row and preview).
    func hasPicture(slot: CameraSlot, documents: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.fileURL(slot: slot, documents: documents).path)
    }

    /// Imports a picture (the bytes a PhotosPicker returned) for one camera:
    /// decoded once to validate it, re-encoded as PNG and written atomically.
    /// Returns a user-facing error when the data is not an image.
    @discardableResult
    func importPicture(_ data: Data, slot: CameraSlot, documents: URL) -> String? {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else {
            return L10n.tr("That file is not a picture this app can read.")
        }
        let pixelSize = Self.scaledSize(for: CGSize(width: cgImage.width,
                                                    height: cgImage.height))
        let rendered = UIGraphicsImageRenderer(size: pixelSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
        guard let png = rendered.pngData() else {
            return L10n.tr("The picture could not be saved.")
        }
        let folder = Self.folderURL(documents: documents)
        let file = Self.fileURL(slot: slot, documents: documents)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file, options: Data.WritingOptions.atomic)
        } catch {
            return error.localizedDescription
        }
        cache[slot] = nil
        return nil
    }

    /// Removes one camera's chosen picture (the camera's source switch may stay
    /// on Picture; the runtime then sees a black frame for that camera).
    func removePicture(slot: CameraSlot, documents: URL) {
        try? FileManager.default.removeItem(at: Self.fileURL(slot: slot, documents: documents))
        cache[slot] = nil
    }

    /// The picture for the Settings preview, nil when none is installed.
    func previewImage(slot: CameraSlot, documents: URL) -> UIImage? {
        UIImage(contentsOfFile: Self.fileURL(slot: slot, documents: documents).path)
    }

    /// The RGBA frame for the next load, nil when the camera is Blank or the
    /// picture cannot be decoded (the runtime then sees a black frame). The flip
    /// is applied here, so the runtime receives the picture the way the Settings
    /// page shows it. Main thread only (UIKit decode).
    func frame(slot: CameraSlot, flip: CameraFlip, documents: URL) -> CameraRGBAFrame? {
        let file = Self.fileURL(slot: slot, documents: documents)
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey,
                                                              .fileSizeKey]),
              let date = values.contentModificationDate,
              (values.fileSize ?? 0) > 0 else {
            cache[slot] = nil
            return nil
        }
        if let cached = cache[slot], cached.modified == date, cached.flip == flip {
            return cached.frame
        }
        guard let image = UIImage(contentsOfFile: file.path),
              let cgImage = image.cgImage else {
            cache[slot] = nil
            return nil
        }
        let pixelSize = Self.scaledSize(for: CGSize(width: cgImage.width,
                                                    height: cgImage.height))
        let width = Int(pixelSize.width.rounded())
        let height = Int(pixelSize.height.rounded())
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: &bytes,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width * 4,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else {
            return nil
        }
        // The runtime's frame is top row first; Core Graphics draws with its
        // origin at the lower left, so flip the context before drawing.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        if flip.flipsVertically {
            Self.flipRows(&bytes, width: width, height: height)
        }
        if flip.flipsHorizontally {
            Self.flipColumns(&bytes, width: width, height: height)
        }
        let frame = CameraRGBAFrame(data: Data(bytes), width: width, height: height)
        cache[slot] = CachedFrame(frame: frame, modified: date, flip: flip)
        return frame
    }

    /// Swaps the top and bottom halves of the RGBA buffer row by row (the
    /// vertical flip and half of the 180-degree flip).
    private static func flipRows(_ bytes: inout [UInt8], width: Int, height: Int) {
        let rowBytes = width * 4
        guard rowBytes > 0, height > 1 else { return }
        for row in 0..<(height / 2) {
            let top = row * rowBytes
            let bottom = (height - 1 - row) * rowBytes
            for index in 0..<rowBytes {
                bytes.swapAt(top + index, bottom + index)
            }
        }
    }

    /// Mirrors every row left to right (the horizontal flip and half of the
    /// 180-degree flip).
    private static func flipColumns(_ bytes: inout [UInt8], width: Int, height: Int) {
        guard width > 1, height > 0 else { return }
        for row in 0..<height {
            let start = row * width * 4
            for column in 0..<(width / 2) {
                let left = start + column * 4
                let right = start + (width - 1 - column) * 4
                for channel in 0..<4 {
                    bytes.swapAt(left + channel, right + channel)
                }
            }
        }
    }

    /// The picture size after the longer-side cap, at least one pixel. Both the
    /// import path and the decode path use it, so the stored PNG and the frame
    /// handed to the runtime have the same size.
    private static func scaledSize(for size: CGSize) -> CGSize {
        let longer = max(size.width, size.height)
        guard longer > CGFloat(maximumDimension), longer >= 1 else {
            return CGSize(width: max(size.width.rounded(), 1),
                          height: max(size.height.rounded(), 1))
        }
        let scale = CGFloat(maximumDimension) / longer
        return CGSize(width: max((size.width * scale).rounded(), 1),
                      height: max((size.height * scale).rounded(), 1))
    }
}
