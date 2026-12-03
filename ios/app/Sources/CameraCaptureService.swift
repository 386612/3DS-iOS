//
//  CameraCaptureService.swift
//  3ds2apple
//
//  0.5.0 final: the emulated cameras can use this device's real camera. The app
//  captures the camera live (AVFoundation), converts each frame to the RGBA8
//  format the runtime takes, applies the per-slot flip and pushes it with
//  zk_set_camera_frame while the game runs (gpu patch makes the FFI live, so no
//  reload is needed). Capture starts when a game is loaded and stops when the
//  game is released or the app goes to the background.
//
//  Hardware note: an iPhone can only capture from one physical camera at a
//  time for this use (multi-cam capture needs newer hardware). When both the
//  inner and an outer camera are set to Camera, the back camera wins (the two
//  outer cameras show the same back lens) and the inner one stays black; the
//  console cameras are independent, so this is a documented limitation and the
//  user can use a still picture for the inner camera instead.
//
//  The frame size is bounded to CameraCaptureService.maximumDimension on the
//  longer side and frames are throttled to about 12 fps per camera, which is
//  plenty for a 3DS camera and keeps the CPU/GPU cost small.
//

import AVFoundation
import CoreVideo
import Foundation
import UIKit

/// One camera slot's live-camera request.
struct CameraCaptureRequest {
    let slot: CameraSlot
    let preference: CameraDevicePreference
    let flip: CameraFlip

    init(slot: CameraSlot, preference: CameraDevicePreference, flip: CameraFlip) {
        self.slot = slot
        self.preference = preference
        self.flip = flip
    }
}

final class CameraCaptureService: NSObject {
    /// Longer side cap for a pushed frame (the runtime accepts up to 4096 per
    /// side / 32 MiB; the 3DS cameras are tiny, 1024 is already generous).
    static let maximumDimension = 1024
    /// About 12 fps per camera: smooth enough for the 3DS camera applets and
    /// cheap enough to leave the GPU alone.
    static let frameInterval: CFTimeInterval = 1.0 / 12.0

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    /// Serial queue for session configuration/start/stop. Frame delivery uses
    /// its own queue (the output's delegate queue).
    private let sessionQueue = DispatchQueue(label: "com.kratos.3ds2apple.camera.session")
    private let frameQueue = DispatchQueue(label: "com.kratos.3ds2apple.camera.frames")

    /// Slots delivered by the active capture, with their flip. Set on the
    /// session queue; the delegate only reads it after the session starts.
    /// Guarded by sessionQueue (the session queue is the single writer and the
    /// frame delegate reads a snapshot through it).
    private var activeSlots: [CameraSlot: CameraFlip] = [:]
    private var activeRole: CameraDeviceRole?
    private var onFrame: ((CameraSlot, CameraRGBAFrame) -> Void)?
    private var lastDelivery: [CameraSlot: CFTimeInterval] = [:]
    private var hasLoggedOneCameraLimit = false

    /// The interface orientation the camera picture is being shown in. Only
    /// touched on the main thread (start() and the rotation observer); the
    /// session queue receives it as a parameter when applying the connection
    /// orientation.
    private var currentOrientation: CameraInterfaceOrientation = .portrait
    private var activeIsFrontCamera = false
    private var orientationObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?

    // MARK: - Authorization

    static var authorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static var isAuthorized: Bool { authorizationStatus == .authorized }

    /// Asks for camera access the first time (the Info.plist
    /// NSCameraUsageDescription is shown in the system prompt). The answer
    /// arrives on the main queue.
    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        switch authorizationStatus {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
        }
    }

    /// A user-facing line for the Settings row: authorized / not asked yet /
    /// denied.
    static var authorizationText: String {
        switch authorizationStatus {
        case .authorized: return L10n.tr("Camera access allowed.")
        case .notDetermined: return L10n.tr("Camera access is requested the first time a camera is used.")
        case .denied, .restricted: return L10n.tr("Camera access is denied. Allow it in Settings -> 3ds2apple -> Camera.")
        @unknown default: return L10n.tr("Camera access is unavailable.")
        }
    }

    // MARK: - Device discovery

    /// The physical cameras this device can offer for one role. The wide-angle
    /// back camera always exists on an iPhone; the front camera exists on
    /// devices without a camera too (returns nil then).
    static func captureDevice(for role: CameraDeviceRole) -> AVCaptureDevice? {
        switch role {
        case .front:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                ?? AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        case .backWide:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .backUltraWide:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .backTelephoto:
            return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        }
    }

    static func deviceName(for role: CameraDeviceRole) -> String? {
        captureDevice(for: role)?.localizedName
    }

    /// Whether this hardware really has the role's lens (the capture path falls
    /// back to the wide camera, so the picker must not offer a lens the device
    /// does not have).
    static func hasDevice(for role: CameraDeviceRole) -> Bool {
        switch role {
        case .front:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil
                || AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) != nil
        case .backWide:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
        case .backUltraWide:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
        case .backTelephoto:
            return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) != nil
        }
    }

    /// The device-preferences the picker can offer on this hardware (the
    /// default always; front/back lenses only when the device really has them).
    static func availablePreferences() -> [CameraDevicePreference] {
        var preferences: [CameraDevicePreference] = [.defaultDevice]
        if hasDevice(for: .front) { preferences.append(.front) }
        if hasDevice(for: .backWide) { preferences.append(.backWide) }
        if hasDevice(for: .backUltraWide) { preferences.append(.backUltraWide) }
        if hasDevice(for: .backTelephoto) { preferences.append(.backTelephoto) }
        return preferences
    }

    // MARK: - Lifecycle

    override init() {
        super.init()
        // The camera picture follows the interface/device rotation. The device
        // notifications make the next captured frame upright in the new
        // orientation (no session restart needed); the current interface
        // orientation is also read when capture starts.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshOrientation()
        }
        // Moving the app to the foreground can expose a new interface
        // orientation without a fresh device-rotation event (for example after
        // a call or the app switcher); re-apply it to the live connection.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshOrientation(force: true)
        }
    }

    deinit {
        if let orientationObserver {
            NotificationCenter.default.removeObserver(orientationObserver)
        }
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    var isRunning: Bool {
        var running = false
        sessionQueue.sync { running = session.isRunning }
        return running
    }

    /// Starts (or restarts) the live capture for the given requests. Returns a
    /// user-facing reason when capture cannot start (no camera, permission).
    /// The frames are delivered from the capture queue; the caller hops to the
    /// runtime queue for zk_set_camera_frame.
    @discardableResult
    func start(requests: [CameraCaptureRequest],
               onFrame: @escaping (CameraSlot, CameraRGBAFrame) -> Void) -> String? {
        stop()
        guard !requests.isEmpty else { return nil }
        guard Self.isAuthorized else {
            return L10n.tr("Camera access is not allowed.")
        }

        // Only one physical camera can be captured at a time for this use: the
        // back camera wins when both sides are requested (the outer cameras are
        // the stereo pair; the inner one can use a still picture instead).
        let resolved = requests.map { ($0, $0.preference.resolved(for: $0.slot)) }
        let backRequests = resolved.filter { $0.1.isBack }
        let frontRequests = resolved.filter { !$0.1.isBack }
        let chosen: [(request: CameraCaptureRequest, role: CameraDeviceRole)]
        if !backRequests.isEmpty {
            let role = backRequests.map { $0.1 }.first { $0 != .backWide } ?? .backWide
            chosen = backRequests.map { ($0.0, role) }
            if !frontRequests.isEmpty, !hasLoggedOneCameraLimit {
                hasLoggedOneCameraLimit = true
                AppLog.log("[3ds2apple] camera: %ld inner camera request(s) left out; this device captures one physical camera at a time (back camera chosen)", frontRequests.count)
            }
        } else {
            chosen = frontRequests
        }
        guard let role = chosen.first?.role,
              let device = Self.captureDevice(for: role) else {
            return L10n.tr("No usable camera was found on this device.")
        }

        let slots = Dictionary(uniqueKeysWithValues: chosen.map { ($0.request.slot, $0.request.flip) })
        AppLog.log("[3ds2apple] camera: live capture from %@ for %ld camera(s)",
                   device.localizedName, slots.count)
        // Read the interface orientation on the main thread (start() is called
        // from the game session on the main thread) and hand it to the session
        // queue with the configuration.
        let orientation = Self.currentCameraOrientation()
        currentOrientation = orientation
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.onFrame = onFrame
            self.activeRole = role
            self.activeSlots = slots
            self.lastDelivery = [:]
            self.configureAndStart(device: device, orientation: orientation)
        }
        return nil
    }

    /// Stops the live capture (game exit, background, source change).
    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.session.isRunning else {
                self.activeSlots = [:]
                self.activeRole = nil
                self.onFrame = nil
                return
            }
            self.session.stopRunning()
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs { self.session.removeOutput(output) }
            self.session.commitConfiguration()
            self.activeSlots = [:]
            self.activeRole = nil
            self.onFrame = nil
            AppLog.log("[3ds2apple] camera: live capture stopped")
        }
    }

    private func configureAndStart(device: AVCaptureDevice,
                                   orientation: CameraInterfaceOrientation) {
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        session.sessionPreset = .high
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                AppLog.log("[3ds2apple] camera: the capture session cannot take %@", device.localizedName)
                return
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            AppLog.log("[3ds2apple] camera: could not open %@: %@", device.localizedName, error.localizedDescription)
            return
        }
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            AppLog.log("[3ds2apple] camera: the capture session cannot add the video output")
            return
        }
        session.addOutput(output)
        activeIsFrontCamera = device.position == .front
        applyOrientationLocked(orientation)
        session.commitConfiguration()
        session.startRunning()
        AppLog.log("[3ds2apple] camera: capture started (%@, %@)",
                   device.localizedName, orientation.rawValue)
    }

    // MARK: - Orientation

    /// Reads the current interface orientation (main thread). The window scene
    /// is authoritative for the app's UI; if there is no active scene yet, the
    /// physical device orientation is used, then portrait.
    private static func currentCameraOrientation() -> CameraInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first {
            switch scene.interfaceOrientation {
            case .portrait: return .portrait
            case .portraitUpsideDown: return .portraitUpsideDown
            case .landscapeLeft: return .landscapeLeft
            case .landscapeRight: return .landscapeRight
            @unknown default: break
            }
        }
        switch UIDevice.current.orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }

    /// Rotation observer, main thread: remember the new orientation and apply it
    /// to the live connection on the session queue. Frames captured after this
    /// are already upright in the new orientation.
    private func refreshOrientation(force: Bool = false) {
        let orientation = Self.currentCameraOrientation()
        guard force || orientation != currentOrientation else { return }
        currentOrientation = orientation
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.applyOrientationLocked(orientation)
            AppLog.log("[3ds2apple] camera: orientation -> %@", orientation.rawValue)
        }
    }

    /// Applies the pure orientation mapping to the video connection; called on
    /// the session queue (after addOutput or on rotation).
    private func applyOrientationLocked(_ orientation: CameraInterfaceOrientation) {
        guard let connection = output.connection(with: .video) else { return }
        let mapping = CameraOrientationMath.mapping(interface: orientation,
                                                    isFrontCamera: activeIsFrontCamera)
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = mapping.videoOrientation.avOrientation
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mapping.mirrorsHorizontally
        }
    }

    // MARK: - Frames

    /// Converts one sample buffer to an RGBA8 frame, bounded to maximumDimension.
    static func convertedFrame(from sampleBuffer: CMSampleBuffer) -> CameraRGBAFrame? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, rowBytes >= width * 4 else { return nil }
        let longer = max(width, height)
        let scale = longer > maximumDimension
            ? Double(maximumDimension) / Double(longer)
            : 1.0
        let outWidth = max(Int((Double(width) * scale).rounded()), 1)
        let outHeight = max(Int((Double(height) * scale).rounded()), 1)
        var bytes = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
        let source = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<outHeight {
            let sourceY = min(Int(Double(y) * Double(height) / Double(outHeight)), height - 1)
            let sourceRow = sourceY * rowBytes
            let destinationRow = y * outWidth * 4
            for x in 0..<outWidth {
                let sourceX = min(Int(Double(x) * Double(width) / Double(outWidth)), width - 1)
                let s = sourceRow + sourceX * 4
                let d = destinationRow + x * 4
                bytes[d] = source[s + 2]
                bytes[d + 1] = source[s + 1]
                bytes[d + 2] = source[s]
                bytes[d + 3] = 255
            }
        }
        return CameraRGBAFrame(data: Data(bytes), width: outWidth, height: outHeight)
    }
}

extension CameraCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let state: (slots: [CameraSlot: CameraFlip],
                    handler: ((CameraSlot, CameraRGBAFrame) -> Void)?) =
            sessionQueue.sync { (activeSlots, onFrame) }
        guard !state.slots.isEmpty,
              let onFrame = state.handler,
              let frame = Self.convertedFrame(from: sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        for (slot, flip) in state.slots {
            let last = lastDelivery[slot] ?? 0
            guard now - last >= Self.frameInterval else { continue }
            lastDelivery[slot] = now
            guard let flipped = CameraFrameMath.applying(flip,
                                                         to: frame.data,
                                                         width: frame.width,
                                                         height: frame.height) else { continue }
            onFrame(slot, CameraRGBAFrame(data: flipped,
                                          width: frame.width,
                                          height: frame.height))
        }
    }
}

// MARK: - Pure mapping to AVFoundation

private extension CameraVideoOrientation {
    var avOrientation: AVCaptureVideoOrientation {
        switch self {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }
}
