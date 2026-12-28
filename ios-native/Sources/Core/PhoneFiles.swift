import PDFKit
import UIKit
import Vision

/// Файлы для модели телефона: текст из них достаёт сам телефон. В сообщении файл лежит текстом (Markdown), поэтому его
/// поймут и модели ПК, если продолжить сессию с ними.
enum PhoneFiles {
    static let maxBytes = 20 << 20
    private static let maxCharacters = 400_000
    /// Сколько контекста могут занять файлы одного сообщения.
    private static let share = 40
    private static let maxPages = 12

    private static let unreadable = "Не удалось прочитать файл. Подойдут текст, код, CSV, PDF, Word (.docx), Excel (.xlsx) и картинки."

    // MARK: - Текст файла

    static func text(_ data: Data, name: String) throws -> String {
        guard data.count <= maxBytes else { throw AttachmentError(message: "Выберите файл размером до 20 МБ.") }
        let raw: String?
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": raw = try pdf(data)
        case "docx": raw = OfficeText.docx(data)
        case "xlsx": raw = OfficeText.xlsx(data)
        case "html", "htm": raw = PageText.parse(PageText.decode(data, contentType: "text/html")).text
        case "rtf":
            raw = (try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))?.string
        case "doc", "xls", "ppt", "pptx", "odt", "ods", "pages", "numbers", "key", "zip", "rar", "7z", "mp3", "m4a", "wav", "mov", "mp4":
            raw = nil
        default: raw = plain(data)
        }
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw AttachmentError(message: unreadable)
        }
        return String(text.prefix(maxCharacters))
    }

    /// Файл из вопроса модели ПК: тип главнее имени.
    fileprivate static func text(_ file: Whole) -> String? {
        guard file.url.utf8.count <= maxBytes / 3 * 4 + 200, let data = ImageStore.decode(dataURL: file.url) else { return nil }
        return try? text(data, name: file.kind.map { "файл." + $0 } ?? file.name)
    }

    /// Обычный текст в UTF-8, UTF-16 или Windows-1251; `nil` — это не текст.
    static func plain(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        let clean = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        // Нулевые байты — признак двоичного файла.
        guard !clean.prefix(8192).contains(0) else { return nil }
        if let text = String(data: clean, encoding: .utf8) { return text }
        guard let text = String(data: clean, encoding: .windowsCP1251) else { return nil }
        let strange = text.unicodeScalars.prefix(4096).filter { $0.value < 32 && ![9, 10, 13].contains($0.value) }.count
        return strange == 0 ? text : nil
    }

    private static func pdf(_ data: Data) throws -> String? {
        guard let document = PDFDocument(data: data) else { return nil }
        guard !document.isLocked else { throw AttachmentError(message: "PDF защищён паролем.") }
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }
        let parts = pages.map { ($0.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        if parts.reduce(0, { $0 + $1.count }) >= 40 * max(1, min(pages.count, maxPages)) {
            return parts.enumerated().filter { !$0.element.isEmpty }.map { "[Страница \($0.offset + 1)]\n\($0.element)" }.joined(separator: "\n\n")
        }
        // Текста в файле нет — это скан: читаем картинки страниц.
        let scanned = pages.prefix(maxPages).enumerated().compactMap { index, page -> String? in
            guard !Task.isCancelled else { return nil }
            let box = page.bounds(for: .mediaBox)
            let scale = 1800 / max(1, max(box.width, box.height))
            let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            guard let picture = image.cgImage, let text = recognize(picture), !text.isEmpty else { return nil }
            return "[Страница \(index + 1)]\n\(text)"
        }
        return scanned.joined(separator: "\n\n")
    }

    // MARK: - Текст с фото

    /// Текст с картинки: русский и английский. `nil` — картинку не открыть.
    static func recognize(_ data: Data) -> String? {
        ImageStore.downsample(data, maxPixel: 2400)?.cgImage.flatMap { recognize($0) }
    }

    static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
        // Vision считает от нижнего края; слова одной строки стоят почти на одной высоте.
        let found = (request.results ?? []).compactMap { item -> (box: CGRect, text: String)? in
            guard let text = item.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            return (item.boundingBox, text)
        }
        return lines(found)
    }

    /// Собирает слова в строки сверху вниз, внутри строки — слева направо.
    static func lines(_ found: [(box: CGRect, text: String)]) -> String {
        var rows: [(middle: CGFloat, height: CGFloat, items: [(x: CGFloat, text: String)])] = []
        for item in found.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last, abs(last.middle - item.box.midY) < max(last.height, item.box.height) * 0.5 {
                rows[rows.count - 1].items.append((item.box.minX, item.text))
            } else {
                rows.append((item.box.midY, item.box.height, [(item.box.minX, item.text)]))
            }
        }
        return rows.map { row in row.items.sorted { $0.x < $1.x }.map { $0.text }.joined(separator: " ") }.joined(separator: "\n")
    }

    // MARK: - В запросе

    /// Файл, который лежит в переписке целиком: так их прикладывают к вопросам моделям ПК.
    struct Whole: Sendable {
        let key: String
        let name: String
        let kind: String?
        let url: String
    }

    private static let office = "data:application/vnd.openxmlformats-officedocument."
    private static let kinds = [("data:application/pdf;", "pdf"), (office + "wordprocessingml.document;", "docx"),
                                (office + "spreadsheetml.sheet;", "xlsx"), (office + "presentationml.presentation;", "pptx")]

    private static func store(_ megabytes: Int) -> NSCache<NSString, NSString> {
        let cache = NSCache<NSString, NSString>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    private static let cache = store(8)
    /// Текст из файлов, которые лежат целиком; пустой — прочитать не вышло.
    private static let texts = store(16)

    /// Файл лежит целиком: текста в переписке у него нет.
    static func kind(whole url: String) -> String? { kinds.first { url.hasPrefix($0.0) }?.1 }

    private static func name(_ item: [String: Any]) -> String {
        (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Файл"
    }

    private static func whole(_ message: [String: Any], _ index: Int, _ item: [String: Any]) -> Whole? {
        guard item["text"] == nil, let url = item["dataUrl"] as? String, let kind = kind(whole: url) else { return nil }
        let key = "\((message["id"] as? String) ?? "")|\(index)|\(name(item))|\(url.utf8.count)"
        return Whole(key: key, name: name(item), kind: kind, url: url)
    }

    /// Из каких файлов этих сообщений текст ещё не достали.
    static func unread(_ messages: [[String: Any]]) -> [Whole] {
        messages.flatMap { message in
            ((message["attachments"] as? [[String: Any]]) ?? []).enumerated().compactMap { whole(message, $0.offset, $0.element) }
        }
        .filter { texts.object(forKey: $0.key as NSString) == nil }
    }

    /// Достаёт из них текст — один раз, дальше он берётся готовым. Отмена прерывает чтение, недочитанное не запоминается.
    static func read(_ files: [Whole]) async {
        for file in files {
            let work = Task.detached(priority: .userInitiated) { () -> String? in
                let text = PhoneFiles.text(file) ?? ""
                return Task.isCancelled ? nil : text
            }
            guard let text = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() }) else { return }
            texts.setObject(text as NSString, forKey: file.key as NSString, cost: text.utf16.count * 2)
        }
    }

    /// Текст и код: у вопросов моделям ПК они лежат как `text/plain`, у вопросов телефона — как `text/markdown`.
    private static func typed(_ url: String) -> String? {
        guard ["data:text/", "data:application/json;", "data:application/xml;"].contains(where: { url.hasPrefix($0) }),
              let data = ImageStore.decode(dataURL: url) else { return nil }
        let text = plain(data) ?? String(decoding: data, as: UTF8.self)
        return text.utf8.count > maxCharacters ? String(text.prefix(maxCharacters)) : text
    }

    /// Файлы сообщения с их текстом.
    static func contents(_ message: [String: Any]) -> [(name: String, text: String)] {
        ((message["attachments"] as? [[String: Any]]) ?? []).enumerated().compactMap { index, item -> (name: String, text: String)? in
            let name = name(item)
            if let text = item["text"] as? String {
                return ("\(name) (текст с фото)", text.isEmpty ? "Текста на фото нет, само изображение модель не видит." : text)
            }
            if let text = (item["dataUrl"] as? String).flatMap(typed) { return (name, text) }
            guard let file = whole(message, index, item), let text = texts.object(forKey: file.key as NSString) as String? else { return nil }
            return (name, text.isEmpty ? "Прочитать этот файл не удалось." : text)
        }
    }

    /// Текст файлов сообщения для модели. Не помещается — из каждого файла берутся места по вопросу. Зависит только от самого
    /// сообщения и контекста: в следующих запросах этот текст тот же, и модель его не перечитывает.
    static func block(_ message: [String: Any], capacity: Int) -> String {
        guard message["attachments"] != nil, capacity > 0 else { return "" }
        let question = (message["content"] as? String) ?? ""
        let key = "\((message["id"] as? String) ?? "")|\(capacity)|\(question.hashValue)" as NSString
        if let ready = cache.object(forKey: key) { return ready as String }
        let made = block(contents(message), question: question, budget: capacity * share / 100)
        // Файл ещё не прочитан — текст неполный, запоминать его нельзя.
        if unread([message]).isEmpty { cache.setObject(made as NSString, forKey: key, cost: made.utf16.count * 2) }
        return made
    }

    /// Готовит этот текст заранее и в стороне: на большом документе он собирается долго, и главный поток стоял бы.
    static func prepare(_ messages: [[String: Any]], capacity: Int) async {
        let list = messages.filter { $0["attachments"] != nil }
        guard !list.isEmpty else { return }
        await Task.detached(priority: .userInitiated) {
            for message in list { _ = block(message, capacity: capacity) }
        }.value
    }

    static func block(_ files: [(name: String, text: String)], question: String, budget: Int) -> String {
        guard !files.isEmpty else { return "" }
        let sizes = files.map { PhoneContext.tokens($0.text) }
        // Маленькие файлы идут целиком, остаток делят большие.
        var left = budget, waiting = files.count
        var limits = [Int](repeating: 0, count: files.count)
        for index in sizes.indices.sorted(by: { sizes[$0] < sizes[$1] }) {
            limits[index] = min(sizes[index], max(60, left / max(1, waiting)))
            left -= limits[index]
            waiting -= 1
        }
        return files.indices.map { index -> String in
            let file = files[index]
            guard sizes[index] > limits[index] else { return "[Файл: \(file.name)]\n\(file.text)\n[Конец файла]" }
            let characters = max(200, file.text.count * limits[index] / max(1, sizes[index]))
            let part = PhoneSearch.cut(PhoneSearch.evidence(file.text, focus: question, limit: characters), tokens: limits[index])
            return "[Файл: \(file.name) — файл длинный, ниже только подходящие к вопросу места]\n\(part)\n[Конец отрывков]"
        }
        .joined(separator: "\n\n")
    }
}
