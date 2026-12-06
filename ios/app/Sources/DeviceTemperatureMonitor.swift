import Combine
import Combine
import CoreFoundation
import Darwin
import Foundation

/// Reads internal temperature sensors through the private IOHID event API.
/// Access is optional: if the symbols or sensor services are unavailable, this
/// reader returns nil and does not affect emulation.
private final class DeviceTemperatureReader {
    static let shared = DeviceTemperatureReader()

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private struct Service {
        let reference: CFTypeRef
    }

    private var library: UnsafeMutableRawPointer?
    private var client: CFTypeRef?
    private var setMatching: SetMatchingFn?
    private var copyServices: CopyServicesFn?
    private var copyProperty: CopyPropertyFn?
    private var copyEvent: CopyEventFn?
    private var getFloat: GetFloatFn?
    private var services: [Service] = []

    private init() {
        guard let handle = dlopen(
            "/System/Library/Frameworks/IOKit.framework/IOKit",
            RTLD_NOW
        ) else { return }
        library = handle

        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }

        guard let create = load("IOHIDEventSystemClientCreate", as: CreateFn.self),
              let setMatching = load("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self),
              let copyServices = load("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self),
              let copyProperty = load("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self),
              let copyEvent = load("IOHIDServiceClientCopyEvent", as: CopyEventFn.self),
              let getFloat = load("IOHIDEventGetFloatValue", as: GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return }

        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        rescan()
    }

    /// Highest plausible Celsius value among discovered temperature services.
    func maximumCelsius() -> Double? {
        guard let copyEvent, let getFloat else { return nil }
        let values = services.compactMap { service -> Double? in
            guard let event = copyEvent(service.reference, 15, 0, 0)?.takeRetainedValue() else {
                return nil
            }
            let value = getFloat(event, Int32(15 << 16))
            guard value.isFinite, (-40.0...150.0).contains(value) else { return nil }
            return value
        }
        return values.max()
    }

    private func rescan() {
        guard let client, let setMatching, let copyServices, let copyProperty else { return }
        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xff00,
            "PrimaryUsage": 5
        ]
        setMatching(client, matching as CFDictionary)
        let references = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        services = references.compactMap { reference in
            guard copyProperty(reference, "Product" as CFString)?.takeRetainedValue() != nil else {
                return nil
            }
            return Service(reference: reference)
        }
    }
}

/// Polls only while the temperature line is enabled on the in-game overlay.
@MainActor
final class DeviceTemperatureMonitor: ObservableObject {
    static let shared = DeviceTemperatureMonitor()

    @Published private(set) var maximumCelsius: Double?
    private var timer: Timer?
    private let readQueue = DispatchQueue(label: "3ds2apple.device-temperature")

    private init() {}

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        maximumCelsius = nil
    }

    private func refresh() {
        readQueue.async { [weak self] in
            let value = DeviceTemperatureReader.shared.maximumCelsius()
            Task { @MainActor [weak self] in
                self?.maximumCelsius = value
            }
        }
    }
}
