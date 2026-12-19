import Foundation

/// Reads the CPU die temperature on Apple Silicon.
///
/// Apple publishes no public API for CPU temperature. This uses the private
/// IOHID event-system interface (the same approach as open-source monitors
/// such as Stats and hot): temperature sensors are HID services on the vendor
/// usage page 0xff00 / usage 5, and each yields a `kIOHIDEventTypeTemperature`
/// event.
///
/// Because these symbols are private and undocumented, they are resolved at
/// runtime with `dlopen`/`dlsym` instead of being linked. If Apple removes or
/// renames any of them (or no CPU sensor is found), the reader quietly reports
/// "unavailable" (`read()` returns nil forever) and the UI hides the feature;
/// the app never fails to launch or crashes. Nothing here needs entitlements
/// and nothing is written to the hardware.
///
/// Thread-safety: all state is guarded by a lock, so `read()` may be called
/// from any thread. A read costs roughly a millisecond per sensor (about 25
/// die sensors on an M5), so callers should invoke it off the main thread.
final class CPUTemperatureReader: @unchecked Sendable {
    static let shared = CPUTemperatureReader()

    struct Reading: Equatable {
        let average: Double
        let max: Double
    }

    // Private IOHID signatures (resolved lazily).
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEventType: Int64 = 15 // kIOHIDEventTypeTemperature
    private static let temperatureField = Int32(15 << 16)
    private static let plausibleRange = 5.0...130.0

    private let lock = NSLock()
    private var didDiscover = false
    private var client: AnyObject?
    private var sensors: [AnyObject] = []
    private var copyEvent: CopyEventFn?
    private var getFloat: GetFloatFn?

    private init() {}

    /// False once discovery has run and found no usable CPU sensor.
    var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        discoverIfNeeded()
        return !sensors.isEmpty
    }

    /// Average of the CPU die sensors in °C, or nil if unavailable.
    func read() -> Double? { readDetailed()?.average }

    /// Hottest CPU die sensor in °C, or nil if unavailable.
    func readMax() -> Double? { readDetailed()?.max }

    /// Average and maximum of the CPU die sensors from a single pass.
    func readDetailed() -> Reading? {
        lock.lock(); defer { lock.unlock() }
        discoverIfNeeded()
        guard let copyEvent, let getFloat, !sensors.isEmpty else { return nil }
        var values: [Double] = []
        values.reserveCapacity(sensors.count)
        for sensor in sensors {
            guard let event = copyEvent(sensor, Self.temperatureEventType, 0, 0)?.takeRetainedValue() else { continue }
            let value = getFloat(event, Self.temperatureField)
            if value.isFinite, Self.plausibleRange.contains(value) { values.append(value) }
        }
        guard let top = values.max() else { return nil }
        return Reading(average: values.reduce(0, +) / Double(values.count), max: top)
    }

    // MARK: - Discovery

    /// Caller must hold `lock`.
    private func discoverIfNeeded() {
        guard !didDiscover else { return }
        didDiscover = true

        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return }
        func resolve<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let create = resolve("IOHIDEventSystemClientCreate", as: CreateFn.self),
              let setMatching = resolve("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self),
              let copyServices = resolve("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self),
              let copyProperty = resolve("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self),
              let copyEvent = resolve("IOHIDServiceClientCopyEvent", as: CopyEventFn.self),
              let getFloat = resolve("IOHIDEventGetFloatValue", as: GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }

        let matching: [String: Int] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        _ = setMatching(client, matching as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() else { return }

        var named: [(name: String, service: AnyObject)] = []
        for index in 0..<CFArrayGetCount(services) {
            guard let raw = CFArrayGetValueAtIndex(services, index) else { continue }
            let service = unsafeBitCast(raw, to: AnyObject.self)
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            named.append((name, service))
        }

        // M-series SoCs expose the CPU/SoC die as "PMU tdie*" / "PMU2 tdie*".
        // Older parts only have per-cluster "pACC/eACC MTR Temp Sensor*".
        var chosen = named.filter { $0.name.contains("tdie") }
        if chosen.isEmpty {
            chosen = named.filter { $0.name.hasPrefix("pACC MTR Temp") || $0.name.hasPrefix("eACC MTR Temp") }
        }
        guard !chosen.isEmpty else { return }

        self.client = client
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        self.sensors = chosen.map { $0.service }
    }
}
