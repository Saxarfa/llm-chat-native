import Foundation
@testable import LLMChat

/// Ответ сервера в тестах: вместо сети — функция. Своё имя узла у каждого сервера, чтобы тесты не мешали друг другу.
@MainActor
final class StubServer {
    typealias Handler = @MainActor (_ method: String, _ path: String, _ body: [String: Any]) async throws -> [String: Any]

    /// Запросы по порядку: «PUT /api/chats/c».
    private(set) var log: [String] = []
    let api: APIClient
    private let handler: Handler
    private let host = "stub-" + UUID().uuidString.lowercased() + ".test"

    init(_ handler: @escaping Handler) {
        self.handler = handler
        api = APIClient(baseURL: URL(string: "http://\(host)")!, token: "t1", protocols: [StubProtocol.self])
        StubProtocol.servers[host] = self
    }

    fileprivate func answer(_ method: String, _ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        log.append(method + " " + path)
        return try await handler(method, path, body)
    }
}

/// Перехват запросов `APIClient`. Код ответа — из `APIError`, 0 — сбой связи.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var servers: [String: StubServer] = [:]
    private var work: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let body = Self.body(request)
        work = Task { @MainActor in
            guard let url = request.url, let host = url.host, let server = Self.servers[host] else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
                return
            }
            var status = 200
            var json: [String: Any] = [:]
            do {
                let path = url.path + (url.query.map { "?" + $0 } ?? "")
                json = try await server.answer(request.httpMethod ?? "GET", path, body)
            } catch let error as APIError where error.status != 0 {
                status = error.status
                json = ["detail": error.message]
            } catch {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            guard !Task.isCancelled, let data = try? JSONSerialization.data(withJSONObject: json),
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { work?.cancel() }

    /// Тело запроса `URLSession` отдаёт перехватчику потоком.
    private static func body(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
