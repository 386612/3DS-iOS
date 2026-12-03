//
//  CameraFrameMath.swift
//  3ds2apple
//
//  Shared RGBA frame maths for the camera settings (0.5.0 final): applying the
//  CameraFlip to an RGBA8 buffer, and converting one BGRA pixel buffer row into
//  an RGBA row. Foundation only, so the host unit tests can cover the flips.
//
//  Both the still-picture path (CameraFrameStore) and the live-camera path
//  (CameraCaptureService) hand the runtime a top-row-first RGBA8 frame; the flip
//  is applied here, before the frame is pushed.
//

import Foundation

// MARK: - Capture orientation mapping (0.5.1 beta3 fix)

/// The interface/device orientation the live camera is being shown in. Kept
/// Foundation-only so the mapping below is covered by the host unit tests; the
/// capture service converts UIInterfaceOrientation/UIDeviceOrientation to it.
enum CameraInterfaceOrientation: String, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
}

/// The orientation to request from AVCaptureConnection for one interface
/// orientation. This mirrors AVCaptureVideoOrientation's four values without
/// importing AVFoundation in the test target.
enum CameraVideoOrientation: String, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
}

/// The AVFoundation connection settings for one camera/orientation pair.
struct CameraOrientationMapping: Equatable {
    let videoOrientation: CameraVideoOrientation
    /// The front (selfie) camera is delivered mirrored, like a preview; the
    /// outer/back cameras are not mirrored.
    let mirrorsHorizontally: Bool
}

enum CameraOrientationMath {
    /// Maps the interface orientation to the AVCaptureVideoOrientation that
    /// makes the camera picture upright. The left/right values are deliberately
    /// crossed: AVCaptureVideoOrientation is described from the camera's point
    /// of view, while UIDevice/UIInterfaceOrientation is described from the
    /// user's. The front camera is mirrored, matching the usual selfie preview;
    /// the per-slot CameraFlip is applied after this, on the RGBA frame.
    static func mapping(interface: CameraInterfaceOrientation,
                        isFrontCamera: Bool) -> CameraOrientationMapping {
        let video: CameraVideoOrientation
        switch interface {
        case .portrait:
            video = .portrait
        case .portraitUpsideDown:
            video = .portraitUpsideDown
        case .landscapeLeft:
            video = .landscapeRight
        case .landscapeRight:
            video = .landscapeLeft
        }
        return CameraOrientationMapping(videoOrientation: video,
                                        mirrorsHorizontally: isFrontCamera)
    }
}

enum CameraFrameMath {
    /// Applies one flip to a tightly packed RGBA8 buffer (width * height * 4
    /// bytes, row 0 first). Returns nil when the buffer size does not match.
    static func applying(_ flip: CameraFlip, to data: Data, width: Int, height: Int) -> Data? {
        guard width > 0, height > 0, data.count == width * height * 4 else { return nil }
        guard flip != .none else { return data }
        var bytes = [UInt8](data)
        if flip.flipsVertically {
            flipRows(&bytes, width: width, height: height)
        }
        if flip.flipsHorizontally {
            flipColumns(&bytes, width: width, height: height)
        }
        return Data(bytes)
    }

    /// Swaps the top and bottom halves row by row (the vertical flip and half of
    /// the 180-degree flip).
    static func flipRows(_ bytes: inout [UInt8], width: Int, height: Int) {
        let rowBytes = width * 4
        guard rowBytes > 0, height > 1, bytes.count == rowBytes * height else { return }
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
    static func flipColumns(_ bytes: inout [UInt8], width: Int, height: Int) {
        guard width > 1, height > 0, bytes.count == width * height * 4 else { return }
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

    /// Copies one BGRA row into an RGBA row. The camera delivers
    /// kCVPixelFormatType_32BGRA; the runtime takes RGBA8. Alpha is forced to
    /// 255 because the emulated camera picture is opaque.
    static func copyBGRAToRGBA(source: UnsafePointer<UInt8>,
                               sourceOffset: Int,
                               sourcePixelStep: Int,
                               destination: inout [UInt8],
                               destinationOffset: Int,
                               width: Int) {
        guard width > 0 else { return }
        for x in 0..<width {
            let s = sourceOffset + x * sourcePixelStep
            let d = destinationOffset + x * 4
            guard d + 3 < destination.count else { return }
            destination[d] = source[s + 2]
            destination[d + 1] = source[s + 1]
            destination[d + 2] = source[s]
            destination[d + 3] = 255
        }
    }
}
