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
    let documentID: UUID?

    init(json: String, section: String = "overview", documentID: UUID? = nil) {
        self.documentID = documentID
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
    // A bare host:port is a web address. Never prepend https to a custom URI.
    private static func parsed(_ raw: String) throws -> URL {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = s.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*:"#, options: .regularExpression) != nil
        let hostPort = s.range(of: #"(?i)^(localhost|[a-z0-9\-]+(?:\.[a-z0-9\-]+)+):[0-9]+([/?#]|$)"#, options: .regularExpression) != nil
        let input = explicit && !hostPort ? s : "https://" + s
        guard !s.isEmpty, !s.contains("\\"), s.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: input), url.user == nil, url.password == nil,
              let scheme = url.scheme?.lowercased(), scheme.count <= 64,
              !["javascript","vbscript","data","blob","file","filesystem","about","webkit","webkit-extension",
                "applewebdata","itms-services","prefs","app-prefs"].contains(scheme) else {
            throw LensError("Недопустимый адрес. Уберите логин и пароль и проверьте схему.")
        }
        return url
    }

    static func webPage(_ url: URL, allowHTTP: Bool) -> Bool {
        guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 443) else { return false }
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || (allowHTTP && scheme == "http")
    }

    static func address(_ raw: String, allowHTTP: Bool = false) throws -> URL {
        let url = try parsed(raw)
        guard webPage(url, allowHTTP: allowHTTP) else {
            if !allowHTTP && url.scheme?.lowercased() == "http" {
                throw LensError("Для перехода по HTTP включите «Настройки → Разрешить HTTP». Отдельный GET требует HTTPS.")
            }
            throw LensError("Нужен веб-адрес с именем хоста. Другие схемы можно передать приложению через «Настройки → Внешние ссылки».")
        }
        return url
    }

    static func external(_ raw: String) throws -> URL? {
        let url = try parsed(raw)
        guard let scheme = url.scheme?.lowercased(), !["http","https"].contains(scheme) else { return nil }
        guard !["ws","wss"].contains(scheme) else {
            throw LensError("WebSocket открывается скриптом сайта. Включите «Расширения → Потоки» и откройте «Сеть».")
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
            if url.pathExtension.lowercased() == "zip" {
                return Source(name: url.lastPathComponent, text:data.base64EncodedString(), role:"lenszip")
            }
            if ["pcap", "cap", "pcapng"].contains(url.pathExtension.lowercased()) {
                return Source(name: url.lastPathComponent, text: data.base64EncodedString(), role: "packets")
            }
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
