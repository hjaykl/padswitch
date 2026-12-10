import Foundation
import IOBluetooth
import IOKit
import IOKit.hid

/// Read-only lookups against IOKit / IOBluetooth.
enum Devices {
    struct HID: Hashable {
        var product: String
        var transport: String

        var transportLabel: String {
            transport.localizedCaseInsensitiveContains("bluetooth") ? "Bluetooth" : transport
        }
    }

    /// Attached HID devices whose product name contains `name`. A Bluetooth
    /// keyboard's entry disappears as soon as its profile switches elsewhere.
    static func hid(matching name: String) -> [HID] {
        guard !name.isEmpty else { return [] }
        var found = Set<HID>()
        forEach(serviceClass: kIOHIDDeviceKey) { s in
            if let p = string(s, kIOHIDProductKey), p.localizedCaseInsensitiveContains(name) {
                found.insert(HID(product: p, transport: string(s, kIOHIDTransportKey) ?? "?"))
            }
        }
        return found.sorted { $0.product < $1.product }
    }

    /// Whether a Bluetooth HID device with this address is attached, i.e. its
    /// input channel is up (Apple devices put the address in SerialNumber).
    static func hidPresent(address: String) -> Bool {
        let want = normalise(address)
        var found = false
        forEach(serviceClass: kIOHIDDeviceKey) { s in
            if string(s, kIOHIDSerialNumberKey).map(normalise) == want { found = true }
        }
        return found
    }

    /// Battery percentage reported for a device, matched by Bluetooth address
    /// when given, otherwise by product name.
    static func battery(product name: String, address: String? = nil) -> Int? {
        let want = address.map(normalise)
        var result: Int?
        for cls in ["AppleDeviceManagementHIDEventService", kIOHIDDeviceKey] {
            forEach(serviceClass: cls) { s in
                guard result == nil else { return }
                let addr = (string(s, "DeviceAddress") ?? string(s, kIOHIDSerialNumberKey)).map(normalise)
                let addrMatch = want != nil && addr == want
                let nameMatch = want == nil
                    && (string(s, kIOHIDProductKey)?.localizedCaseInsensitiveContains(name) ?? false)
                guard addrMatch || nameMatch else { return }
                let v = IORegistryEntrySearchCFProperty(
                    s, kIOServicePlane, "BatteryPercent" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively))
                if let n = v as? Int, (0...100).contains(n) { result = n }
            }
            if result != nil { break }
        }
        return result
    }

    static func paired() -> [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    }

    // MARK: helpers

    private static func normalise(_ a: String) -> String {
        a.lowercased().filter { $0.isHexDigit }
    }

    private static func string(_ s: io_registry_entry_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    private static func forEach(serviceClass: String, _ body: (io_service_t) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(serviceClass), &it)
            == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            body(s)
            IOObjectRelease(s)
        }
    }
}

/// Opens a Bluetooth connection without blocking the main thread.
final class Connector: NSObject {
    private var completion: ((IOReturn) -> Void)?

    /// Returns the immediate result; `completion` runs later only if that was success.
    func connect(_ device: IOBluetoothDevice, completion: @escaping (IOReturn) -> Void) -> IOReturn {
        self.completion = completion
        let r = device.openConnection(self)
        if r != kIOReturnSuccess { self.completion = nil }
        return r
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        let c = completion
        completion = nil
        c?(status)
    }
}
