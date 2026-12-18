import Foundation

enum Appearance: String, Codable, CaseIterable {
    case automatic, dark, light
    var title: String {
        switch self {
        case .automatic: return "Система"
        case .dark: return "Тёмная"
        case .light: return "Светлая"
        }
    }
}

enum SearchProvider: String, Codable, CaseIterable {
    case disabled, duck, google, yandex
    var title: String {
        switch self {
        case .disabled: return "Только адрес"
        case .duck: return "DuckDuckGo"
        case .google: return "Google"
        case .yandex: return "Яндекс"
        }
    }

    // Only send an explicit search on submit. Don't send typed URLs, credentials or schemes to a search service.
    func destination(_ raw: String) -> String {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = term.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard self != .disabled, !first.isEmpty, !term.contains("@"), !term.contains("://"),
              !first.contains("."), !first.contains("/"), !first.contains(":"),
              !term.contains("?"), !term.contains("="), !first.contains("\\"),
              first.lowercased() != "localhost" else { return term }
        let base: String
        switch self {
        case .duck: base = "https://duckduckgo.com/"
        case .google: base = "https://www.google.com/search"
        case .yandex: base = "https://ya.ru/search/"
        case .disabled: return term
        }
        var c = URLComponents(string: base)
        c?.queryItems = [URLQueryItem(name: self == .yandex ? "text" : "q", value: term)]
        return c?.string?.replacingOccurrences(of: "+", with: "%2B") ?? term
    }
}

extension BrowserPreferences {
    static func origin(_ url: URL?) -> String? {
        guard let url, Documents.webPage(url, allowHTTP: true), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    func zoom(for url: URL?, saved: Bool) -> Int {
        guard saved, let key = Self.origin(url), let percent = siteScales?[key] else { return zoom }
        return max(50, min(200, percent))
    }

    mutating func setZoom(_ percent: Int?, for url: URL?) {
        guard let key = Self.origin(url) else { return }
        var scales = siteScales ?? [:]
        scales[key] = percent.map { max(50, min(200, $0)) }
        siteScales = scales.isEmpty ? nil : scales
    }

    // A PWA opened from a private tab never promotes that session to disk.
    func session(pwa: Bool, privateTab: Bool, hasParent: Bool) -> PWASession {
        guard pwa else { return privateTab ? .temporary : .saved }
        if pwaSession == .fromTab && hasParent { return .fromTab }
        if privateTab || pwaSession == .temporary { return .temporary }
        return .saved
    }
}

// Store URL bookmarks and view position only. WebKit is responsible for cookies and site databases.
struct TabBookmark: Identifiable, Codable, Equatable {
    let id: UUID
    let address: String
    let appStart: String?
    let parent: UUID?
    let offset: Double
    let game: UUID?
    let profile: PWARendering?
    var host: String { URL(string: address)?.host ?? address }
    var isPWA: Bool { appStart != nil }

    init?(id: UUID, url: URL?, start: URL?, persistent: Bool, parent: UUID? = nil,
          offset: Double = 0, game: UUID? = nil, profile: PWARendering? = nil) {
        guard persistent, let url, let path = Self.safeAddress(url) else { return nil }
        if let start {
            guard let initial = Self.safeAddress(start) else { return nil }
            appStart = initial
        } else { appStart = nil }
        self.id = id
        address = path
        self.parent = parent
        self.offset = offset.isFinite ? min(10_000_000, max(0, offset)) : 0
        self.game = game
        self.profile = start == nil ? nil : profile
    }

    static func safeAddress(_ url: URL) -> String? {
        guard Documents.webPage(url, allowHTTP: true), TelegramLink.classify(url) == nil else { return nil }
        let path = Documents.redacted(url)
        return path.utf8.count <= 4096 && !path.isEmpty ? path : nil
    }

    func permitted(_ settings: BrowserPreferences) -> Bool {
        guard let url = try? Documents.address(address, allowHTTP: settings.allowHTTP),
              Self.safeAddress(url) == address, offset.isFinite, (0...10_000_000).contains(offset) else { return false }
        if let appStart {
            guard let root = try? Documents.address(appStart, allowHTTP: settings.allowHTTP),
                  Self.safeAddress(root) == appStart,
                  settings.navigation == .inside || Documents.sameOrigin(root, url) else { return false }
        }
        return true
    }
}

struct LensSession: Codable, Equatable {
    var tabs: [TabBookmark] = []
    var active: UUID?
    var closed: [TabBookmark] = []

    mutating func rememberClosed(_ item: TabBookmark, limit: Int) {
        closed.removeAll { $0.address == item.address && $0.appStart == item.appStart }
        closed.insert(item, at: 0)
        closed = Array(closed.prefix(max(0, limit)))
    }

    func allowed(_ settings: BrowserPreferences) -> LensSession {
        var ids = Set<UUID>()
        let open = settings.restoreTabs ? Array(tabs.filter { $0.permitted(settings) && ids.insert($0.id).inserted }.prefix(24)) : []
        let recent = Array(closed.filter { $0.permitted(settings) && ids.insert($0.id).inserted }.prefix(settings.recentLimit))
        return LensSession(tabs: open, active: open.first(where: { $0.id == active })?.id ?? open.first?.id, closed: recent)
    }

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LensSession", isDirectory: true).appendingPathComponent("tabs.json")
    }

    static func read(settings: BrowserPreferences, from url: URL = file) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)).allowed(settings)
    }

    func write(settings: BrowserPreferences, to url: URL = file) throws {
        let safe = allowed(settings)
        let fm = FileManager.default
        if safe.tabs.isEmpty && safe.closed.isEmpty {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            return
        }
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(safe)
        #if os(iOS)
        var directory = folder, flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: url, options: .atomic)
        #endif
    }
}


enum PWARendering: String, Codable, CaseIterable {
    case light, clean, standard
    var title: String {
        switch self {
        case .light: return "Лёгкий PWA"
        case .clean: return "Без скриптов Lens"
        case .standard: return "PWA с обработкой CSS"
        }
    }
    var detail: String {
        switch self {
        case .light: return "Только standalone и matchMedia. Без сканирования стилей, подмены сетевых API и визуальных модулей."
        case .clean: return "Страница работает в обычном режиме WebKit с компактной панелью. Имитация PWA и автоматические скрипты Lens выключены."
        case .standard: return "Имитация standalone, доступные стили display-mode и выбранные модули Lens."
        }
    }
}

