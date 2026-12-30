import Foundation
import Darwin

/// Sum physical LAN/Wi-Fi interfaces once. Don't count VPN tunnels a second time.
struct InterfaceSample {
    let uptime: TimeInterval
    let counters: [String: (UInt32, UInt32)]

    static func capture() -> Self {
        var head: UnsafeMutablePointer<ifaddrs>?
        var counters = [String: (UInt32, UInt32)]()
        if getifaddrs(&head) == 0, let head {
            defer { freeifaddrs(head) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = head
            while let entry = cursor?.pointee {
                cursor = entry.ifa_next
                guard entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), entry.ifa_flags & UInt32(IFF_UP) != 0,
                      let raw = entry.ifa_data, let name = entry.ifa_name else { continue }
                let id = String(cString: name)
                guard id.hasPrefix("en") else { continue }
                let data = raw.assumingMemoryBound(to: if_data.self).pointee
                counters[id] = (data.ifi_ibytes, data.ifi_obytes)
            }
        }
        return Self(uptime: ProcessInfo.processInfo.systemUptime, counters: counters)
    }

    func rates(since previous: Self) -> SystemVitals.Rates? {
        let dt = uptime - previous.uptime
        guard (0.1...12).contains(dt), !counters.isEmpty, counters.keys == previous.counters.keys else { return nil }
        var input: Double = 0, output: Double = 0
        for (name, new) in counters {
            // A decrease can be a wrap or a reset. Wait for a new baseline.
            guard let old = previous.counters[name], new.0 >= old.0, new.1 >= old.1 else { return nil }
            input += Double(new.0 - old.0)
            output += Double(new.1 - old.1)
        }
        return .init(received: Int64(input / dt), sent: Int64(output / dt))
    }
}
