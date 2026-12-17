import Foundation

struct BrowserPreferences: Codable, Equatable {
    var javaScript = true
    var blockThirdParty = false
    var includeCache = false
    var remoteInspector = false
    // Optional backing fields let 2.0 settings decode without resetting other keys.
    private var http: Bool?
    private var external: Bool?
    var allowHTTP: Bool {
        get { http ?? false }
        set { http = newValue }
    }
    var externalLinks: Bool {
        get { external ?? false }
        set { external = newValue }
    }
    var zoom = 100
    var modules: Set<String> = []
    private static let key = "Lens.browser.v2"

    static func read(from store: UserDefaults = .standard) -> Self {
        guard let data = store.data(forKey: key),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        value.zoom = min(200, max(50, value.zoom))
        return value
    }

    func save(to store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key) }
    }
}

struct LaunchPin: Codable, Identifiable {
    var id = UUID()
    let name: String
    let address: String
    let standalone: Bool

    init(name: String, url: URL, standalone: Bool) {
        self.name = String((name.isEmpty ? (url.host ?? "Сайт") : name).prefix(70))
        address = Documents.redacted(url)
        self.standalone = standalone
    }

    private static let key = "Lens.pins.v2"
    static func read(from store: UserDefaults = .standard) -> [Self] {
        guard let data = store.data(forKey: key),
              let items = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return items.filter { (try? Documents.address($0.address, allowHTTP: true)) != nil }
    }
    static func save(_ items: [Self], to store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) { store.set(data, forKey: key) }
    }
}

struct DisplayStatus: Decodable {
    let standalone: Bool
    let media: Bool
    let manifest: String
    let apple: String
    let icon: String
    let title: String
}

struct WebManifest: Decodable {
    var name: String?
    var short_name: String?
    var start_url: String?
    var display: String?
    var scope: String?

    func launchAddress(relativeTo manifest: URL, page: URL) -> URL? {
        guard let path = start_url, !path.isEmpty,
              let resolved = URL(string: path, relativeTo: manifest)?.absoluteURL,
              let url = try? Documents.address(resolved.absoluteString, allowHTTP: true),
              Documents.sameOrigin(page, url) else { return nil }
        return url
    }
}

extension Documents {
    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard webPage(a, allowHTTP: true), webPage(b, allowHTTP: true),
              let scheme = a.scheme?.lowercased(), scheme == b.scheme?.lowercased() else { return false }
        let port = scheme == "http" ? 80 : 443
        return a.host?.lowercased() == b.host?.lowercased() && (a.port ?? port) == (b.port ?? port)
    }
}
