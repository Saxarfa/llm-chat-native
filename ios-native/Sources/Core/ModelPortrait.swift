import Foundation

enum ContextLevel: String, CaseIterable {
    case normal, medium, high

    init(fraction: Double?) {
        let percent = ((fraction ?? 0) * 100).rounded()
        self = percent >= 90 ? .high : percent >= 70 ? .medium : .normal
    }

    init(metrics: [String: Any]) {
        func number(_ key: String) -> Double? { (metrics[key] as? NSNumber)?.doubleValue }
        guard let prompt = number("promptTokens"), prompt > 0, let size = number("contextSize"), size > 0 else {
            self = .normal
            return
        }
        // В новых метриках токены промежуточных вызовов уже входят в итог, а в старых — нет.
        let previous = number("statsVersion") == 2 ? number("previousToolTokens") ?? 0 : 0
        let completion = number("lastCompletionTokens") ?? max(0, (number("tokens") ?? 0) - previous)
        self.init(fraction: (prompt + completion) / size)
    }

    var title: String {
        switch self {
        case .normal: return "До 70%"
        case .medium: return "70–89%"
        case .high: return "От 90%"
        }
    }
}

struct Portrait: Equatable {
    enum Mode: String { case pixel, photo, initial }
    var mode: Mode
    var character: String
    var color: String
    var faces: [String: String]

    init(_ id: String, profile: [String: Any]) {
        let saved = ChatConfig.dict(profile["pixelAvatar"])
        let hasPhoto = ChatConfig.text(profile["avatar"]) != nil
        switch profile["avatarMode"] as? String {
        case "initial": mode = .initial
        case "pixel": mode = .pixel
        default: mode = hasPhoto ? .photo : .pixel
        }
        // FNV-1a по единицам UTF-16, как Math.imul + charCodeAt в modelAvatar.ts.
        let seed = id.utf16.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let shapes = PortraitCatalog.automaticCharacters, colors = PortraitCatalog.automaticColors
        let shape = saved["character"] as? String ?? ""
        character = PortraitCatalog.bodies[shape] != nil ? shape : shapes[Int(seed) % shapes.count]
        let hex = saved["color"] as? String ?? ""
        color = Self.rgb(hex) == nil ? colors[Int(seed >> 16) % colors.count] : hex
        let expressions = ChatConfig.dict(saved["faces"])
        faces = ["normal": "smile", "medium": "focus", "high": "alarm"]
        for level in ContextLevel.allCases {
            if let face = expressions[level.rawValue] as? String, PortraitCatalog.faces[face] != nil {
                faces[level.rawValue] = face
            }
        }
    }

    func face(_ level: ContextLevel) -> String { faces[level.rawValue] ?? "smile" }

    static func rgb(_ hex: String) -> UInt32? {
        guard hex.first == "#", hex.utf8.count == 7, hex.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(hex.dropFirst(), radix: 16)
    }

    var patch: [String: Any] {
        ["avatarMode": mode.rawValue, "pixelAvatar": ["character": character, "color": color, "faces": faces] as [String: Any]]
    }
}
