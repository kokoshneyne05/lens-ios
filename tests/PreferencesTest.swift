import Foundation

@main
struct PreferencesTest {
    static func main() throws {
        let suite = "LensTests." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        var settings = BrowserPreferences.read(from: store)
        precondition(settings.javaScript && !settings.includeCache && settings.modules.isEmpty)
        let old = #"{"javaScript":false,"includeCache":true,"remoteInspector":false,"blockThirdParty":true,"zoom":120,"modules":["links"]}"#
        store.set(Data(old.utf8), forKey: "Lens.browser.v2")
        let migrated = BrowserPreferences.read(from: store)
        precondition(migrated.zoom == 120 && migrated.allowHTTP && migrated.externalLinks && migrated.modules.contains("links"))
        precondition(migrated.telegram && migrated.navigation == .inside && migrated.downloads && migrated.pwaSession == .saved)
        var policy = migrated
        let bot = URL(string: "https://t.me/ExampleBot?start=launch_21%2Dabc")!
        precondition(TelegramLink.appFallback(bot)?.absoluteString == "tg://resolve?domain=ExampleBot&start=launch_21%2Dabc")
        precondition(TelegramLink.username(bot) == "ExampleBot")
        func route(_ raw: String, trusted: Bool = true, clicked: Bool = false, main: Bool = true) -> LinkAction {
            LinkAction.route(URL(string: raw)!, preferences: policy, pwa: true, trustedFrame: trusted, clicked: clicked, main: main)
        }
        for link in ["tg://resolve?domain=ExampleBot&start=login", "tg:resolve?domain=ExampleBot",
                     bot.absoluteString, "https://telegram.me/ExampleBot?start=x"] {
            precondition(route(link) == .telegram, link)
            precondition(route(link, clicked: true) == .telegram)
            precondition(route(link, trusted: false) == .denied)
        }
        precondition(route("tg://resolve?domain=ExampleBot", main: false) == .telegram)
        precondition(route("https://t.me/ExampleBot", main: false) == .normal)
        precondition(route("https://oauth.telegram.org/auth?bot_id=1") == .login)
        for link in ["tg://resolve/path?domain=x","tg://resolve:123?domain=x","tg:resolveX?domain=x",
                     "tg://test@resolve?domain=x","tg://resolve.evil.test/"] {
            precondition(TelegramLink.classify(URL(string:link)!) == nil,link)
        }
        for link in ["https://t.me.bad.test/path", "https://t.me:8080/a", "https://user@t.me/a",
                     "https://test.test/t.me", "https://oauth.telegram.org.evil.test/", "http://t.me/"] {
            precondition(TelegramLink.classify(URL(string: link)!) == nil, link)
        }
        for link in ["https://t.me/ExampleBot?domain=other&start=abc", "https://t.me/ExampleBot/path?start=abc"] {
            precondition(TelegramLink.appFallback(URL(string: link)!) == nil)
        }
        policy.telegramRedirects = false
        precondition(route(bot.absoluteString) == .denied)
        precondition(route(bot.absoluteString, clicked: true) == .telegram)
        policy.telegram = false
        precondition(route(bot.absoluteString, clicked: true) == .denied)
        policy.allowHTTP = false
        policy.externalLinks = false
        policy.automaticWindows = false
        policy.navigation = .browser
        precondition(route("https://other.test/") == .browser)
        policy.pwaSession = .saved
        policy.popups = false
        policy.linkLog = true
        policy.downloads = false
        policy.save(to: store)
        precondition(BrowserPreferences.read(from: store) == policy)
        settings.allowHTTP = true
        settings.externalLinks = true
        settings.javaScript = false
        settings.zoom = 130
        settings.modules = ["links", "frames"]
        settings.blockThirdParty = true
        settings.includeCache = true
        settings.save(to: store)
        precondition(BrowserPreferences.read(from: UserDefaults(suiteName: suite)!) == settings)
        settings.zoom = 400
        settings.save(to: store)
        precondition(BrowserPreferences.read(from: store).zoom == 200)
        let page = try Documents.address("lab.test/demo?query=private#hash")
        let m = try Documents.address("lab.test/app/demo.webmanifest")
        let pin = LaunchPin(name: "Тест", url: page, standalone: true)
        LaunchPin.save([pin], to: store)
        let loaded = LaunchPin.read(from: store).first!
        precondition(loaded.address == "https://lab.test/demo" && loaded.standalone)
        let app = WebManifest(start_url: "launch")
        precondition(app.launchAddress(relativeTo: m, page: page)?.absoluteString == "https://lab.test/app/launch")
        for other in ["https://other.test/", "http://lab.test/", "//lab.test:444/app", "https://u@lab.test/"] {
            precondition(WebManifest(start_url: other).launchAddress(relativeTo: m, page: page) == nil)
        }
        let insecure = try Documents.address("http://lab.test/app?secret=value", allowHTTP: true)
        LaunchPin.save([LaunchPin(name: "HTTP", url: insecure, standalone: true)], to: store)
        precondition(LaunchPin.read(from: store).first?.address == "http://lab.test/app")
        precondition(Documents.sameOrigin(insecure, URL(string: "http://lab.test:80/path")!))
        precondition(!Documents.sameOrigin(insecure, URL(string: "http://lab.test:443/path")!))
        precondition(!Documents.sameOrigin(insecure, page))
        precondition(WebManifest(start_url: "/launch").launchAddress(relativeTo: insecure, page: insecure)?.scheme == "http")
        let doc = try Inspection(files: [Source(name:"До.html",text:"A"),Source(name:"После.html",text:"B")], section:"compare")
        precondition(doc.section == "compare" && doc.json.contains("После.html"))
        print("Preferences, pins, comparison and PWA URL checks OK")
    }
}
