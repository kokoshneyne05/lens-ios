import Foundation

@main
struct SessionTest {
    static func main() throws {
        let suite = "LensTests." + UUID().uuidString
        let store = UserDefaults(suiteName:suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = dir.appendingPathComponent("tabs.json")
        defer { store.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        var p = BrowserPreferences()
        precondition(p.restoreTabs && p.rememberPosition && !p.privateByDefault)
        precondition(p.session(pwa:false,privateTab:false,hasParent:false) == .saved)
        precondition(p.session(pwa:true,privateTab:false,hasParent:true) == .saved)
        precondition(p.session(pwa:true,privateTab:true,hasParent:true) == .temporary)
        p.pwaSession = .fromTab
        precondition(p.session(pwa:true,privateTab:true,hasParent:true) == .fromTab)
        precondition(p.session(pwa:true,privateTab:true,hasParent:false) == .temporary)
        p.pwaSession = .temporary
        precondition(p.session(pwa:true,privateTab:false,hasParent:true) == .temporary)
        let first = try Documents.address("https://lab.test/a?q=secret#token")
        let second = try Documents.address("https://lab.test:443/b")
        let different = try Documents.address("https://lab.test:444/")
        p.setZoom(145,for:first)
        precondition(p.zoom(for:second,saved:true) == 145)
        precondition(p.zoom(for:different,saved:true) == 100)
        precondition(p.zoom(for:first,saved:false) == 100)
        p.theme = .light
        p.renderingMode = .clean
        p.compactBar = true
        p.search = .duck
        p.save(to:store)
        let read = BrowserPreferences.read(from:store)
        precondition(read == p && read.pwaSession == .temporary)
        precondition(p.search.destination("apple.com") == "apple.com")
        precondition(p.search.destination("https://lab.test/?secret") == "https://lab.test/?secret")
        precondition(p.search.destination("hello world").hasPrefix("https://duckduckgo.com/?q="))
        let a = TabBookmark(id:UUID(), url:first, start:nil, persistent:true)!
        let b = TabBookmark(id:UUID(), url:second, start:first, persistent:true, parent:a.id, offset:86.25, profile:.light)!
        let c = TabBookmark(id:UUID(), url:different, start:nil, persistent:true)!
        precondition(TabBookmark(id:UUID(), url:first, start:nil, persistent:false) == nil)
        precondition(TabBookmark(id:UUID(), url:URL(string:"tg://resolve?domain=test"), start:nil,persistent:true) == nil)
        precondition(TabBookmark(id:UUID(), url:URL(string:"https://user:test@lab.test/"), start:nil,persistent:true) == nil)
        var s = LensSession(tabs:[a,b],active:b.id)
        s.rememberClosed(c,limit:10)
        try s.write(settings:p,to:file)
        let disk = try String(contentsOf:file,encoding:.utf8)
        precondition(!disk.contains("secret") && !disk.contains("token"))
        let restored = try LensSession.read(settings:p,from:file)
        precondition(restored == s && restored.tabs[1].offset == 86.25 && restored.tabs[1].isPWA && restored.tabs[1].profile == .light)
        s.tabs.removeLast()
        s.rememberClosed(b,limit:1)
        precondition(s.closed == [b] && s.allowed(p).active == a.id)
        p.restoreTabs = false
        try s.write(settings:p,to:file)
        let onlyClosed = try LensSession.read(settings:p,from:file)
        precondition(onlyClosed.tabs.isEmpty && onlyClosed.closed == [b])
        p.recentLimit = 0
        try s.write(settings:p,to:file)
        precondition(!FileManager.default.fileExists(atPath:file.path))
        print("Session disk roundtrip, private tabs, URL minimization, zoom, mode and closed tabs OK")
    }
}
