import Compression
import Foundation

/// Чтение ZIP без сторонних библиотек: DOCX и XLSX — архивы с XML внутри. Только то, что нужно им: файлы без сжатия и Deflate.
struct ZipArchive {
    private struct Entry {
        var method: Int
        var packed: Int
        var size: Int
        var header: Int
    }

    private let data: Data
    private var entries: [String: Entry] = [:]

    /// Больше столько один файл из архива не распаковываем: защита от «бомбы».
    private static let limit = 64 << 20

    var names: [String] { entries.keys.sorted() }

    /// `nil` — не ZIP или список файлов испорчен.
    init?(_ source: Data) {
        data = Data(source)
        guard data.count >= 22, let end = Self.findEnd(data) else { return nil }
        guard let count = Self.u16(data, end + 10), let start = Self.u32(data, end + 16) else { return nil }
        var place = start
        for _ in 0..<count {
            guard Self.u32(data, place) == 0x0201_4B50, let flags = Self.u16(data, place + 8), let method = Self.u16(data, place + 10),
                  let packed = Self.u32(data, place + 20), let size = Self.u32(data, place + 24), let name = Self.u16(data, place + 28),
                  let extra = Self.u16(data, place + 30), let comment = Self.u16(data, place + 32), let header = Self.u32(data, place + 42),
                  place + 46 + name <= data.count else { return nil }
            let title = String(decoding: data[(place + 46)..<(place + 46 + name)], as: UTF8.self)
            // Зашифрованные файлы не читаем.
            if flags & 1 == 0 { entries[title] = Entry(method: method, packed: packed, size: size, header: header) }
            place += 46 + name + extra + comment
        }
    }

    /// Содержимое файла архива.
    func read(_ name: String) -> Data? {
        guard let entry = entries[name], entry.size <= Self.limit, Self.u32(data, entry.header) == 0x0403_4B50,
              let nameLength = Self.u16(data, entry.header + 26), let extra = Self.u16(data, entry.header + 28) else { return nil }
        let start = entry.header + 30 + nameLength + extra
        guard start >= 0, entry.packed >= 0, start + entry.packed <= data.count else { return nil }
        let body = data.subdata(in: start..<(start + entry.packed))
        switch entry.method {
        case 0: return body
        case 8: return Self.inflate(body, size: entry.size)
        default: return nil
        }
    }

    private static func inflate(_ packed: Data, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        guard !packed.isEmpty else { return nil }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int in
            packed.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = target.bindMemory(to: UInt8.self).baseAddress, let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, size, from, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? out : nil
    }

    /// Запись конца архива: стоит последней, за ней бывает только комментарий.
    private static func findEnd(_ data: Data) -> Int? {
        var place = data.count - 22
        let first = max(0, data.count - 22 - 65_535)
        while place >= first {
            if u32(data, place) == 0x0605_4B50 { return place }
            place -= 1
        }
        return nil
    }

    private static func u16(_ data: Data, _ place: Int) -> Int? {
        guard place >= 0, place + 2 <= data.count else { return nil }
        return Int(data[place]) | Int(data[place + 1]) << 8
    }

    private static func u32(_ data: Data, _ place: Int) -> Int? {
        guard let low = u16(data, place), let high = u16(data, place + 2) else { return nil }
        return low | high << 16
    }
}
