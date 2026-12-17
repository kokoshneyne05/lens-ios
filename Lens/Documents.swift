import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LensError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

struct Source: Codable {
    var name: String
    var text: String
    var url: String? = nil
    var mime: String? = nil
    var status: Int? = nil
    var role = "file"
}

struct Inspection: Identifiable {
    let id = UUID()
    let json: String
    let section: String

    init(json: String, section: String = "overview") {
        self.json = json
        self.section = section
    }

    init(files: [Source], section: String = "overview") throws {
        struct Input: Encodable {
            let kind = "files"
            let files: [Source]
        }
        let data = try JSONEncoder().encode(Input(files: files))
        self.init(json: String(decoding: data, as: UTF8.self), section: section)
    }
}

enum Documents {
    static func address(_ raw: String) throws -> URL {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = s.contains("://") ? s : "https://" + s
        guard let url = URL(string: input), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              !s.isEmpty, !s.contains("\\") else {
            throw LensError("Введите адрес HTTPS без логина и пароля.")
        }
        return url
    }

    static func redacted(_ url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.query = nil
        c?.fragment = nil
        c?.user = nil
        c?.password = nil
        return c?.string ?? ""
    }

    static func localFiles(_ urls: [URL]) throws -> [Source] {
        guard !urls.isEmpty, urls.count <= 30 else { throw LensError("Выберите от 1 до 30 файлов.") }
        var remaining = 12_000_000
        return try urls.map { url in
            #if os(iOS)
            let permitted = url.startAccessingSecurityScopedResource()
            defer { if permitted { url.stopAccessingSecurityScopedResource() } }
            #endif
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: remaining + 1) ?? Data()
            remaining -= data.count
            guard remaining >= 0 else { throw LensError("Суммарный лимит файлов — 12 МБ.") }
            guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
                throw LensError("Для импорта нужен текст UTF-8. \(url.lastPathComponent) прочитать не удалось.")
            }
            return Source(name: url.lastPathComponent, text: text)
        }
    }

    static func output(_ data: Data, extension ext: String) throws -> URL {
        guard ["zip", "txt", "json"].contains(ext), data.count <= 20_000_000 else {
            throw LensError("Недопустимый формат или размер экспорта.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Lens.\(ext)")
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        return url
    }
}

#if os(iOS)
// Independent GET. No shared cookies, cache, stored credentials or automatic redirects.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension Documents {
    static func download(_ url: URL) async throws -> Source {
        _ = try address(url.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 35
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse else { throw LensError("Нет ответа HTTP.") }
        if (300..<400).contains(response.statusCode) {
            let location = response.value(forHTTPHeaderField: "Location")
                .flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
            throw LensError("HTTP \(response.statusCode). Автопереход отключён. Адрес назначения — \(location.map(redacted) ?? "неизвестен")")
        }
        let limit = 5_000_000
        guard response.expectedContentLength <= limit else { throw LensError("Ответ больше 5 МБ.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw LensError("Ответ больше 5 МБ.") }
            data.append(byte)
        }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw LensError("Получен двоичный файл или текст в кодировке, отличной от UTF-8.")
        }
        let name = url.lastPathComponent.isEmpty || url.hasDirectoryPath ? "index.html" : url.lastPathComponent
        return Source(name: name, text: text, url: redacted(url), mime: response.mimeType,
                      status: response.statusCode, role: "source")
    }
}
#endif
