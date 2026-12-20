import Foundation
import IOKit.hidsystem

final class CPUTemperatureReader: @unchecked Sendable {
    static let shared = CPUTemperatureReader()

    #if arch(arm64)
    private typealias CreateClient = @convention(c) (CFAllocator?) -> Unmanaged<IOHIDEventSystemClient>?
    private typealias CopyEvent = @convention(c) (IOHIDServiceClient, UInt32, UnsafeRawPointer?, UInt32) -> Unmanaged<AnyObject>?
    private typealias ReadValue = @convention(c) (AnyObject, UInt32) -> Double

    private let lock = NSLock()
    private let framework = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL)
    private var client: IOHIDEventSystemClient?
    private var sensors: [IOHIDServiceClient] = []
    private var copyEvent: CopyEvent?
    private var readValue: ReadValue?

    private init() {
        guard let framework,
              let create = dlsym(framework, "IOHIDEventSystemClientCreate"),
              let copy = dlsym(framework, "IOHIDServiceClientCopyEvent"),
              let value = dlsym(framework, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: CreateClient.self)(nil)?.takeRetainedValue(),
              let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return }

        var die: [IOHIDServiceClient] = []
        var clusters: [IOHIDServiceClient] = []
        for service in services {
            guard IOHIDServiceClientConformsTo(service, 0xff00, 5) != 0,
                  IOHIDServiceClientCopyProperty(service, "Built-In" as CFString) as? Bool == true,
                  let name = IOHIDServiceClientCopyProperty(service, "Product" as CFString) as? String else { continue }
            if name.hasPrefix("PMU tdie") || name.hasPrefix("PMU2 tdie") {
                die.append(service)
            } else if name.hasPrefix("pACC MTR Temp") || name.hasPrefix("eACC MTR Temp") {
                clusters.append(service)
            }
        }
        guard !die.isEmpty || !clusters.isEmpty else { return }
        self.client = client
        sensors = die.isEmpty ? clusters : die
        copyEvent = unsafeBitCast(copy, to: CopyEvent.self)
        readValue = unsafeBitCast(value, to: ReadValue.self)
    }

    deinit {
        if let framework { dlclose(framework) }
    }

    func read() -> Double? {
        guard let copyEvent, let readValue else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let temperatureEvent: UInt32 = 15
        var total = 0.0
        var count = 0
        for sensor in sensors {
            guard let event = copyEvent(sensor, temperatureEvent, nil, 0)?.takeRetainedValue() else { continue }
            let value = readValue(event, temperatureEvent << 16)
            guard value.isFinite, (5...130).contains(value) else { continue }
            total += value
            count += 1
        }
        return count == 0 ? nil : total / Double(count)
    }
    #else
    private init() {}
    func read() -> Double? { nil }
    #endif
}
