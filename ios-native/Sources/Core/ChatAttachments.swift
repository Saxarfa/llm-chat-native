import Foundation

/// Вложение сообщения в ленте. Сами байты картинки лежат в `ImageStore` под ключом `id`.
struct FeedAttachment: Identifiable, Equatable {
    enum Kind: Equatable {
        case image, pdf, markdown, audio, video, file
    }

    let id: String
    let name: String
    let kind: Kind

    var symbol: String {
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .markdown: return "doc.text"
        case .audio: return "waveform"
        case .video: return "film"
        case .file:
            switch (name as NSString).pathExtension.lowercased() {
            case "docx": return "doc.richtext"
            case "csv", "tsv", "xlsx": return "tablecells"
            case "pptx": return "rectangle.on.rectangle"
            case "txt", "log": return "doc.text"
            default: return "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    static func kind(ofDataURL url: String) -> Kind {
        if url.hasPrefix("data:image/") { return .image }
        if url.hasPrefix("data:application/pdf") { return .pdf }
        if url.hasPrefix("data:text/markdown") { return .markdown }
        if url.hasPrefix("data:audio/") { return .audio }
        if url.hasPrefix("data:video/") { return .video }
        return .file
    }
}

/// Вложение, выбранное для ещё не отправленного сообщения.
struct DraftAttachment: Identifiable, Equatable {
    var id = UUID()
    let name: String
    /// Как ждёт сервер: `data:<тип>;base64,<данные>`.
    let dataURL: String
    let kind: FeedAttachment.Kind
    /// Сколько контекста займёт текст файла (у моделей телефона).
    var tokens: Int?
    /// Ключ миниатюры в `ImageStore` (только у картинок).
    var storeKey: String { "draft:\(id.uuidString)" }

    static func == (left: DraftAttachment, right: DraftAttachment) -> Bool { left.id == right.id }
}

extension DraftAttachment {
    /// Вложение сохранённого черновика — с прежним номером: под ним лежит его файл.
    init?(restored id: String, name: String, dataURL: String, kind: FeedAttachment.Kind, tokens: Int?) {
        guard let id = UUID(uuidString: id), dataURL.hasPrefix("data:") else { return nil }
        self.init(id: id, name: name, dataURL: dataURL, kind: kind, tokens: tokens)
    }
}

struct AttachmentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Файлы, отданные в «Поделиться» и в просмотр. Лежат во временной папке, а сама iOS чистит её редко, поэтому с каждым
/// новым файлом уходят вчерашние.
enum SharedFiles {
    static func write(_ data: Data, as path: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
        sweep(folder)
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Только свои имена: рядом лежат файлы системы и модель, которую сейчас добавляют, — у неё дата исходника.
    static func sweep(_ folder: URL, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("llm-chat-") || name.hasPrefix("Selene-") || UUID(uuidString: name) != nil,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(date) > 86_400, url.pathExtension != "gguf" else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Подготовка вложений так же, как на сайте (`frontend/src/chatAttachments.ts`):
/// картинки ужимаются до 1600 px и JPEG, PDF и Markdown уходят как есть.
enum AttachmentPrep {
    private static let textExtensions: Set<String> = [
        "txt", "csv", "tsv", "json", "jsonl", "yaml", "yml", "xml", "html", "htm", "css", "scss", "less",
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "py", "rs", "go", "swift", "java", "kt", "kts", "c", "h",
        "cpp", "hpp", "cc", "cs", "php", "rb", "sh", "bash", "zsh", "ps1", "bat", "cmd", "sql", "toml",
        "ini", "cfg", "conf", "log", "diff", "patch", "svg", "tex", "r", "lua", "dart", "vue", "svelte",
        "graphql", "proto", "prisma", "dockerfile", "makefile", "gitignore", "env",
    ]
    private static let audioMimes: [String: String] = [
        "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg",
        "m4a": "audio/mp4", "flac": "audio/flac", "aac": "audio/aac",
    ]
    private static let videoMimes: [String: String] = [
        "mp4": "video/mp4", "webm": "video/webm", "mov": "video/quicktime",
    ]
    private static let officeMimes: [String: String] = [
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ]

    static let images: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "bmp"]
    private static let markdown: Set<String> = ["md", "markdown"]

    private static func google(_ model: String) -> Bool { model.hasPrefix("gemini/") }

    /// Системный выбор файлов и проверка перед отправкой используют один список.
    static func extensions(for model: String) -> Set<String> {
        var result = textExtensions.union(markdown).union(images).union(officeMimes.keys).union(["pdf"])
        if google(model) {
            result.formUnion(audioMimes.keys)
            result.formUnion(videoMimes.keys)
        }
        return result
    }

    static func fileKind(_ name: String) -> String {
        let base = name.lowercased()
        if ["dockerfile", "makefile", ".env", ".gitignore"].contains(base) { return String(base.drop(while: { $0 == "." })) }
        return (base as NSString).pathExtension
    }

    /// Готовит вложения по несколько разом и отдаёт в порядке выбора. Больше трёх не помещается: исходник снимка и его
    /// растр вместе — десятки мегабайт.
    @MainActor
    static func inOrder<Source, Made: Sendable>(_ sources: [Source], ahead: Int = 3, make: @escaping @MainActor (Source) async -> Made,
                                                take: (Made) -> Void) async {
        var running: [Task<Made, Never>] = []
        var next = 0
        while next < sources.count || !running.isEmpty {
            while next < sources.count, running.count < ahead {
                let source = sources[next]
                running.append(Task { await make(source) })
                next += 1
            }
            take(await running.removeFirst().value)
        }
    }

    /// Повторная проверка нужна и в очереди: модель могла смениться после выбора файла.
    static func problem(_ items: [DraftAttachment], model: String) -> String? {
        for item in items {
            if PhoneModelID.isPhone(model), ![.markdown, .image].contains(item.kind) {
                return "Для модели на телефоне прикрепите файл «\(item.name)» заново как текст или выберите модель на сервере."
            }
            if item.kind == .video || item.kind == .audio {
                if let reason = mediaProblem(fileKind(item.name), model: model) { return reason }
            }
        }
        return nil
    }

    private static func mediaProblem(_ kind: String, model: String) -> String? {
        if google(model) { return nil }
        if audioMimes[kind] != nil { return "Аудио поддерживают модели Gemini API." }
        return videoMimes[kind] != nil ? "Видео поддерживают модели Gemini API." : nil
    }

    /// Проверяем размер до чтения из iCloud и ещё раз перед кодированием.
    static func check(_ kind: String, size: Int, model: String) throws {
        if let reason = mediaProblem(kind, model: model) { throw AttachmentError(message: reason) }
        let limit: Int, label: String
        if audioMimes[kind] != nil { limit = 24; label = "аудио" }
        else if videoMimes[kind] != nil { limit = 32; label = "видео" }
        else if officeMimes[kind] != nil { limit = 15; label = "документ Office" }
        else if kind == "pdf" { limit = 64; label = "PDF" }
        else if textExtensions.contains(kind) || markdown.contains(kind) { limit = 5; label = "текстовый файл" }
        else { throw AttachmentError(message: "Неподдерживаемый формат файла.") }
        if size > limit << 20 { throw AttachmentError(message: "Выберите \(label) размером до \(limit) МБ.") }
    }

    static func document(_ data: Data, name: String, model: String) throws -> DraftAttachment {
        let kind = fileKind(name)
        try check(kind, size: data.count, model: model)
        let mime: String, type: FeedAttachment.Kind
        if let audio = audioMimes[kind] {
            mime = audio; type = .audio
        } else if let video = videoMimes[kind] {
            let box = String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self)
            let valid = kind == "webm" ? data.starts(with: [0x1A, 0x45, 0xDF, 0xA3])
                : data.count >= 12 && ["ftyp", "moov", "mdat", "wide"].contains(box)
            guard valid else { throw AttachmentError(message: "Не удалось прочитать видео. Выберите другой файл.") }
            mime = video; type = .video
        } else if let office = officeMimes[kind] {
            guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { throw AttachmentError(message: "Не удалось прочитать документ Office.") }
            mime = office; type = .file
        } else if kind == "pdf" {
            guard data.starts(with: "%PDF-".utf8) else { throw AttachmentError(message: "Не удалось прочитать PDF: неверный заголовок файла.") }
            mime = "application/pdf"; type = .pdf
        } else {
            guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
                throw AttachmentError(message: "Не удалось прочитать файл: сохраните его в UTF-8.")
            }
            type = markdown.contains(kind) ? .markdown : .file
            mime = type == .markdown ? "text/markdown" : "text/plain"
        }
        return DraftAttachment(name: name, dataURL: "data:\(mime);base64," + data.base64EncodedString(), kind: type)
    }
}
