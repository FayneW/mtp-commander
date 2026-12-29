import Foundation
import IOKit

/// IOKit runs these callbacks on the main queue. Draining the initial iterator arms
/// notifications without treating every existing peripheral as a new attachment.
final class USBMonitor {
    private let port = IONotificationPortCreate(kIOMainPortDefault)
    private var attached: io_iterator_t = 0
    private var removed: io_iterator_t = 0
    var onAttach: (() -> Void)?
    var onRemove: ((UInt16, UInt16) -> Void)?

    init() {
        guard let port else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            Unmanaged<USBMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator, initial: false)
        }
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"),
                                         callback, context, &attached)
        drain(attached, initial: true)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"),
                                         callback, context, &removed)
        drain(removed, initial: true)
    }

    private func drain(_ iterator: io_iterator_t, initial: Bool) {
        guard iterator != 0 else { return }
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            if initial { continue }
            if iterator == attached { onAttach?() }
            else {
                func read(_ key: String) -> UInt16? {
                    let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
                    return (value as? NSNumber)?.uint16Value
                }
                if let vendor = read("idVendor"), let product = read("idProduct") { onRemove?(vendor, product) }
            }
        }
    }

    deinit {
        if let port { IONotificationPortDestroy(port) }
        if attached != 0 { IOObjectRelease(attached) }
        if removed != 0 { IOObjectRelease(removed) }
    }
}
