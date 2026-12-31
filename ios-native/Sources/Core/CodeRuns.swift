import Foundation

/// Разметка цвета из `nativeHighlight.ts`: пары «длина в UTF-16, номер цвета» подряд от начала кода; -1 — обычный цвет.
enum CodeRuns {
    struct Part: Equatable {
        let text: String
        let color: Int
    }

    /// Цвета кусков, которые стоят в коде друг за другом через перевод строки.
    static func cut(_ texts: [String], runs: [Int]) -> [[Part]] {
        var run = 0, left = runs.first ?? 0
        /// Следующие знаки одного цвета, не больше `most`.
        func take(_ most: Int) -> (length: Int, color: Int) {
            while left == 0, run + 2 < runs.count {
                run += 2
                left = runs[run]
            }
            guard left > 0, run + 1 < runs.count else { return (most, -1) }
            let length = min(left, most)
            left -= length
            return (length, runs[run + 1])
        }
        return texts.map { text in
            let code = text as NSString
            var parts: [Part] = [], at = 0
            while at < code.length {
                let (length, color) = take(code.length - at)
                parts.append(Part(text: code.substring(with: NSRange(location: at, length: length)), color: color))
                at += length
            }
            _ = take(1)
            return parts
        }
    }
}

/// Язык блока кода (`CodeBlock.tsx`, `AgentParts.tsx`, `copyBlock.ts`).
enum CodeLanguage {
    private static let extensions = ["python": "py", "py": "py", "javascript": "js", "js": "js", "typescript": "ts", "ts": "ts", "tsx": "tsx",
                                     "jsx": "jsx", "bash": "sh", "shell": "sh", "sh": "sh", "powershell": "ps1", "html": "html", "css": "css",
                                     "json": "json", "yaml": "yaml", "yml": "yml", "sql": "sql", "java": "java", "c": "c", "cpp": "cpp",
                                     "csharp": "cs", "cs": "cs", "go": "go", "rust": "rs", "ruby": "rb", "php": "php", "swift": "swift",
                                     "kotlin": "kt", "xml": "xml", "markdown": "md", "dockerfile": "dockerfile"]
    private static let texts: Set<String> = ["", "text", "txt", "plaintext", "prompt", "positive_prompt", "positive-prompt", "negative_prompt",
                                             "negative-prompt", "system_prompt", "system-prompt"]

    /// Имя из строки ограждения: первое слово.
    static func name(_ label: String) -> String {
        String(label.split(whereSeparator: { $0 == " " || $0 == "\t" }).first ?? "").lowercased()
    }

    static func isText(_ label: String) -> Bool { texts.contains(name(label)) }

    static func fileName(_ label: String) -> String {
        let name = name(label)
        return (isText(label) ? (name.isEmpty ? "text" : name) : "code") + "." + (extensions[name] ?? "txt")
    }

    /// Язык файла по его расширению.
    static func of(path: String) -> String {
        let ext = path.split(separator: ".", omittingEmptySubsequences: false).last.map { $0.lowercased() } ?? ""
        if ["js", "jsx", "cjs", "mjs", "cjsx", "mjsx"].contains(ext) { return "javascript" }
        return ["ts", "tsx", "cts", "mts", "ctsx", "mtsx"].contains(ext) ? "typescript" : ext
    }
}
