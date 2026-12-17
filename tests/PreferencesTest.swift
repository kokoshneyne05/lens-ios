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
        precondition(migrated.zoom == 120 && !migrated.allowHTTP && !migrated.externalLinks && migrated.modules.contains("links"))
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
