import JavaScriptCore
import Observation
import SwiftUI

/// Цвет кода: тот же highlight.js, что у сайта (`Resources/highlight.js`, `frontend/src/nativeHighlight.ts`), в JavaScriptCore вне
/// главного потока.
actor CodeColors {
    static let shared = CodeColors()
    /// Длиннее — остаётся без цвета, как в правках «Агента» на сайте.
    private static let limit = 64_000
    /// Без работы движок закрывается: он занимает мегабайты.
    private static let rest: Duration = .seconds(30)

    private var context: JSContext?
    private var broken = false
    private var closing: Task<Void, Never>?

    private final class Box {
        let pieces: [AttributedString]
        init(_ pieces: [AttributedString]) { self.pieces = pieces }
    }

    /// Раскрашенное раньше: возврат к сессии показывает цвет с первого кадра.
    nonisolated(unsafe) private static let made: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 120
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    private static func key(_ texts: [String], _ language: String) -> NSString {
        (language + "\n" + texts.joined(separator: "\n")) as NSString
    }

    static func ready(_ texts: [String], _ language: String) -> [AttributedString]? {
        language.isEmpty ? nil : made.object(forKey: key(texts, language))?.pieces
    }

    /// Куски кода, стоящие друг за другом через перевод строки, — в цвете. `nil` — языка нет или код слишком длинный.
    func paint(_ texts: [String], _ language: String, keep: Bool) -> [AttributedString]? {
        let code = texts.joined(separator: "\n")
        guard code.utf16.count <= Self.limit, let runs = runs(code, language) else { return nil }
        let pieces = CodeRuns.cut(texts, runs: runs).map { parts in
            parts.reduce(into: AttributedString()) { text, part in
                var piece = AttributedString(part.text)
                if Theme.code.indices.contains(part.color) { piece.foregroundColor = Theme.code[part.color] }
                text += piece
            }
        }
        if keep { Self.made.setObject(Box(pieces), forKey: Self.key(texts, language), cost: code.utf8.count) }
        return pieces
    }

    private func runs(_ code: String, _ language: String) -> [Int]? {
        guard let engine = open() else { return nil }
        closing?.cancel()
        closing = Task {
            try? await Task.sleep(for: Self.rest)
            if !Task.isCancelled { context = nil }
        }
        let answer = engine.objectForKeyedSubscript("highlightRuns")?.call(withArguments: [code, language])
        engine.exception = nil
        guard let answer, answer.isArray, let list = answer.toArray() as? [NSNumber] else { return nil }
        return list.map(\.intValue)
    }

    private func open() -> JSContext? {
        if let context { return context }
        guard !broken, let file = Bundle.main.url(forResource: "highlight", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8), let made = JSContext() else { return nil }
        made.evaluateScript(script)
        // Сценарий не прочитался — второй раз не пробуем.
        guard made.exception == nil else {
            broken = true
            return nil
        }
        context = made
        return made
    }
}

/// Цвет одного блока. Пока код дописывается, красится последнее, что есть, а не каждый шаг вывода.
@MainActor
@Observable
final class CodePaint {
    private(set) var texts: [String] = []
    private(set) var pieces: [AttributedString] = []
    @ObservationIgnored private var next: (texts: [String], language: String, keep: Bool)?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var unknown: String?

    func paint(_ texts: [String], _ language: String, keep: Bool = true) {
        guard !language.isEmpty, language != unknown, texts != self.texts else { return }
        if let ready = CodeColors.ready(texts, language) {
            next = nil
            (self.texts, pieces) = (texts, ready)
            return
        }
        next = (texts, language, keep)
        guard work == nil else { return }
        work = Task { [weak self] in
            while let job = self?.take() {
                let start = ContinuousClock.now
                let made = await CodeColors.shared.paint(job.texts, job.language, keep: job.keep)
                self?.show(made, of: job.texts, language: job.language)
                // Длинный код красится дольше — и реже.
                if !job.keep { try? await Task.sleep(for: max(.milliseconds(250), (ContinuousClock.now - start) * 3)) }
            }
        }
    }

    private func take() -> (texts: [String], language: String, keep: Bool)? {
        let job = next
        next = nil
        if job == nil { work = nil }
        return job
    }

    private func show(_ made: [AttributedString]?, of texts: [String], language: String) {
        if let made { (self.texts, pieces) = (texts, made) } else { unknown = language }
    }

    /// Кусок в цвете; дописанное после раскраски стоит обычным цветом. `nil` — раскраски этого куска нет.
    func piece(_ index: Int, _ text: String) -> AttributedString? {
        guard pieces.indices.contains(index), texts.indices.contains(index) else { return nil }
        let painted = texts[index]
        if painted == text { return pieces[index] }
        guard !painted.isEmpty, text.starts(withBytesOf: painted) else { return nil }
        return pieces[index] + AttributedString(String(decoding: text.utf8.dropFirst(painted.utf8.count), as: UTF8.self))
    }
}
