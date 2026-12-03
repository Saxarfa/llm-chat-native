import Foundation
import Metal
import os

/// Замеры памяти: предел приложения (за него iOS закрывает приложение) и предел видеочипа — их два,
/// и считаются они отдельно.
enum PhoneMemoryProbe {
    private static let device = MTLCreateSystemDefaultDevice()

    static func sample() -> PhoneMemorySample {
        PhoneMemorySample(footprint: footprint(), available: available(),
                          metal: Int64(device?.currentAllocatedSize ?? 0), metalLimit: metalLimit)
    }

    /// Сколько ещё может занять приложение; 0 — неизвестно (на Mac и в симуляторе).
    static func available() -> Int64 {
        #if os(iOS)
        return Int64(os_proc_available_memory())
        #else
        return 0
        #endif
    }

    /// Предел видеочипа для данных, которыми он пользуется одновременно.
    static var metalLimit: Int64 { Int64(clamping: device?.recommendedMaxWorkingSetSize ?? 0) }

    /// Сколько занимает приложение — в том счёте, по которому его закрывает iOS.
    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(clamping: info.phys_footprint) : 0
    }

    /// Есть ли у приложения право на увеличенный предел памяти. `nil` — профиля нет (симулятор).
    static let increasedLimit: Bool? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return hasIncreasedLimit(profile: data)
    }()

    /// Профиль — подписанный файл, внутри которого обычный plist.
    static func hasIncreasedLimit(profile data: Data) -> Bool? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let body = Data(data[start.lowerBound..<end.upperBound])
        guard let object = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil),
              let plist = object as? [String: Any], let rights = plist["Entitlements"] as? [String: Any] else { return nil }
        return (rights["com.apple.developer.kernel.increased-memory-limit"] as? Bool) ?? false
    }
}
