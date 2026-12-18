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
        get { http ?? true }
        set { http = newValue }
    }
    var externalLinks: Bool {
        get { external ?? true }
        set { external = newValue }
    }
    private var enableTelegram: Bool?
    private var allowTelegramRedirects: Bool?
    private var allowTelegramWindow: Bool?
    private var navigationMode: PWANavigation?
    private var popupWindows: Bool?
    private var scriptWindows: Bool?
    private var sessionMode: PWASession?
    var telegram: Bool {
        get { enableTelegram ?? true }
        set { enableTelegram = newValue }
    }
    var telegramRedirects: Bool {
        get { allowTelegramRedirects ?? true }
        set { allowTelegramRedirects = newValue }
    }
    var telegramWindow: Bool {
        get { allowTelegramWindow ?? true }
        set { allowTelegramWindow = newValue }
    }
    var navigation: PWANavigation {
        get { navigationMode ?? .inside }
        set { navigationMode = newValue }
    }
    var popups: Bool {
        get { popupWindows ?? true }
        set { popupWindows = newValue }
    }
    var automaticWindows: Bool {
        get { scriptWindows ?? true }
        set { scriptWindows = newValue }
    }
    var pwaSession: PWASession {
        get { sessionMode ?? .saved }
        set { sessionMode = newValue }
    }
    private var diagnostics: Bool?
    private var fileManagerEnabled: Bool?
    var linkLog: Bool {
        get { diagnostics ?? false }
        set { diagnostics = newValue }
    }
    var downloads: Bool {
        get { fileManagerEnabled ?? true }
        set { fileManagerEnabled = newValue }
    }
    // Optional on disk, so previously stored settings migrate without discarding explicit choices.
    private var pwaDisplay: PWARendering?
    var renderingMode: PWARendering {
        get { pwaDisplay ?? .standard }
        set { pwaDisplay = newValue }
    }
    private var startPrivate: Bool?
    private var restore: Bool?
    private var autoResume: Bool?
    private var closedLimit: Int?
    private var maximumTabs: Int?
    private var style: Appearance?
    private var provider: SearchProvider?
    private var simpleBar: Bool?
    private var swipe: Bool?
    private var retainScroll: Bool?
    var siteScales: [String:Int]?
    var privateByDefault: Bool {
        get { startPrivate ?? false }
        set { startPrivate = newValue }
    }
    var restoreTabs: Bool {
        get { restore ?? true }
        set { restore = newValue }
    }
    var loadActive: Bool {
        get { autoResume ?? false }
        set { autoResume = newValue }
    }
    var recentLimit: Int {
        get { max(0, min(30, closedLimit ?? 10)) }
        set { closedLimit = newValue }
    }
    var tabLimit: Int {
        get { max(4, min(24, maximumTabs ?? 12)) }
        set { maximumTabs = newValue }
    }
    var theme: Appearance {
        get { style ?? .dark }
        set { style = newValue }
    }
    var search: SearchProvider {
        get { provider ?? .disabled }
        set { provider = newValue }
    }
    var compactBar: Bool {
        get { simpleBar ?? false }
        set { simpleBar = newValue }
    }
    var swipeNavigation: Bool {
        get { swipe ?? true }
        set { swipe = newValue }
    }
    var rememberPosition: Bool {
        get { retainScroll ?? true }
        set { retainScroll = newValue }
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

enum PWANavigation: String, Codable {
    case inside, browser, restricted
}

enum PWASession: String, Codable, CaseIterable {
    case temporary, fromTab, saved

    var title: String {
        switch self {
        case .temporary: return "Приватно"
        case .fromTab: return "Из вкладки"
        case .saved: return "Общее хранилище"
        }
    }

    var description: String {
        switch self {
        case .temporary: return "Для каждого запуска создаётся отдельное временное хранилище."
        case .fromTab: return "На том же сайте PWA наследует хранилище вкладки. При запуске с главной страницы используется режим текущей вкладки."
        case .saved: return "Обычные вкладки и PWA используют одно хранилище Lens на устройстве. Сайт определяет срок действия входа. У Safari своё хранилище."
        }
    }
}

// Compare parsed hosts, never URL prefixes. A bot's start payload stays in the URL passed
// to iOS. Never put that payload in the confirmation text, settings or launch pins.
enum TelegramLink: Equatable {
    case app, universal, oauth

    static func classify(_ url: URL) -> Self? {
        guard url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased() else { return nil }
        let parts = URLComponents(url:url,resolvingAgainstBaseURL:false)
        let host = (parts?.host ?? url.host)?.lowercased()
        if scheme == "tg" {
            // Opaque tg:resolve does not consistently populate URL.path on Darwin.
            guard let parts, parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
            let path = parts.percentEncodedPath.lowercased()
            let bare = (host ?? "").isEmpty && path == "resolve"
            let authority = host == "resolve" && (path.isEmpty || path == "/")
            return bare || authority ? .app : nil
        }
        guard scheme == "https", (url.port ?? 443) == 443 else { return nil }
        switch host {
        case "t.me", "telegram.me", "www.t.me", "www.telegram.me": return .universal
        case "oauth.telegram.org": return .oauth
        default: return nil
        }
    }

    static func username(_ url: URL) -> String? {
        let name: String?
        switch classify(url) {
        case .app:
            name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "domain" })?.value
        case .universal:
            let path = url.path.split(separator: "/")
            name = path.count == 1 ? String(path[0]) : nil
        default: return nil
        }
        guard let name, name.range(of: #"^[a-zA-Z][a-zA-Z0-9_]{2,31}$"#, options: .regularExpression) != nil
        else { return nil }
        return name
    }

    // Some devices open t.me in Safari even with Telegram installed. Use the native
    // equivalent only for an unambiguous single bot path and recognised launch keys.
    static func appFallback(_ url: URL) -> URL? {
        guard classify(url) == .universal, let name = username(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil, let query = parts.percentEncodedQuery,
              let items = parts.queryItems, !items.isEmpty,
              items.allSatisfy({ ["start", "startapp", "startgroup", "startchannel", "mode"].contains($0.name) }),
              items.contains(where: { $0.name.hasPrefix("start") }) else { return nil }
        return URL(string: "tg://resolve?domain=" + name + "&" + query)
    }

    static func permitsWindow(_ url: URL, site: URL) -> Bool {
        guard Documents.webPage(site, allowHTTP: false) else { return false }
        return classify(url) == .oauth || Documents.sameOrigin(site, url)
    }
}

enum LinkAction: Equatable {
    case normal, telegram, login, browser, denied

    static func route(_ url: URL, preferences p: BrowserPreferences, pwa: Bool,
                      trustedFrame: Bool, clicked: Bool, main: Bool) -> Self {
        let kind = TelegramLink.classify(url)
        if let kind, p.telegram {
            // Ordinary embedded t.me widgets must load normally.
            if !main && kind != .app { return .normal }
            guard trustedFrame, clicked || p.telegramRedirects else { return .denied }
            if kind == .oauth { return p.telegramWindow ? .login : .denied }
            return .telegram
        }
        if kind != nil && (pwa || kind == .app) && main { return .denied }
        if pwa && p.navigation == .browser && main && trustedFrame &&
            Documents.webPage(url, allowHTTP: false) { return .browser }
        return .normal
    }
}
