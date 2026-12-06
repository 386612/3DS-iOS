import Combine
import CoreFoundation
import Darwin
import Foundation

/// Reads internal temperature sensors through the private IOHID event API.
/// Sensor access is optional and never participates in emulation.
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
        let product: String
        let identity: String
    }

    private struct Reading {
        let product: String
        let identity: String
        let celsius: Double
    }

    private var library: UnsafeMutableRawPointer?
    private var client: CFTypeRef?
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
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat

        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xff00,
            "PrimaryUsage": 5
        ]
        setMatching(client, matching as CFDictionary)
        let references = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        services = references.enumerated().compactMap { index, reference in
            guard let productValue = copyProperty(reference, "Product" as CFString)?.takeRetainedValue(),
                  let product = productValue as? String else {
                return nil
            }
            let locationValue = copyProperty(reference, "LocationID" as CFString)?.takeRetainedValue()
            let locationID = locationValue as? NSNumber
            let identity = locationID.map {
                "\(product.lowercased())|\(String($0.uint32Value, radix: 16))"
            } ?? "\(product.lowercased())|service-\(index)"
            return Service(reference: reference, product: product, identity: identity)
        }
    }

    /// Returns averages for unique PMU die sensors and unique battery sensors.
    /// Duplicate HID services for the same SMC key are averaged first.
    func temperatureAverages() -> (soc: Double?, battery: Double?) {
        guard let copyEvent, let getFloat else { return (nil, nil) }
        let readings = services.compactMap { service -> Reading? in
            guard let event = copyEvent(service.reference, 15, 0, 0)?.takeRetainedValue() else {
                return nil
            }
            let value = getFloat(event, Int32(15 << 16))
            guard value.isFinite, (-40.0...150.0).contains(value) else { return nil }
            return Reading(product: service.product, identity: service.identity, celsius: value)
        }

        func average(matching predicate: (String) -> Bool) -> Double? {
            let selected = readings.filter { predicate($0.product.lowercased()) }
            let uniqueSensors = Dictionary(grouping: selected, by: \.identity).values.compactMap { copies -> Double? in
                guard !copies.isEmpty else { return nil }
                return copies.map(\.celsius).reduce(0, +) / Double(copies.count)
            }
            guard !uniqueSensors.isEmpty else { return nil }
            return uniqueSensors.reduce(0, +) / Double(uniqueSensors.count)
        }

        let soc = average { $0.hasPrefix("pmu") && $0.contains("tdie") }
        let battery = average { $0.contains("gas gauge battery") || $0.contains("battery") }
        return (soc, battery)
    }
}

/// Polls temperature sensors away from the main and emulation queues.
final class DeviceTemperatureMonitor: ObservableObject {
    static let shared = DeviceTemperatureMonitor()

    @Published private(set) var socAverageCelsius: Double?
    @Published private(set) var batteryAverageCelsius: Double?

    private let readQueue = DispatchQueue(label: "3ds2apple.device-temperature", qos: .utility)
    private var timer: DispatchSourceTimer?

    private init() {}

    func start() {
        readQueue.async { [weak self] in
            guard let self, self.timer == nil else { return }

            let timer = DispatchSource.makeTimerSource(queue: self.readQueue)
            timer.schedule(deadline: .now() + 1, repeating: 5, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                self?.refreshOnReadQueue()
            }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.socAverageCelsius != nil {
                    self.socAverageCelsius = nil
                }
                if self.batteryAverageCelsius != nil {
                    self.batteryAverageCelsius = nil
                }
            }
        }
    }

    /// Called only by the timer on readQueue. Never blocks the main or render queue.
    private func refreshOnReadQueue() {
        let values = DeviceTemperatureReader.shared.temperatureAverages()
        let soc = values.soc.map { Double($0.rounded()) }
        let battery = values.battery.map { Double($0.rounded()) }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.socAverageCelsius != soc {
                self.socAverageCelsius = soc
            }
            if self.batteryAverageCelsius != battery {
                self.batteryAverageCelsius = battery
            }
        }
    }
}
