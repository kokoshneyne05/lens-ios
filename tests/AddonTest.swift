import Foundation

@main
struct AddonTest {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let site = URL(string: "https://shop.example.test/view")!
        let path = dir.appendingPathComponent("lens.user.js")
        let script = """
        // ==UserScript==
        // @name Sample
        // @grant none
        // @match https://*.example.test/view*
        // @match https://unrelated.test/*
        // ==/UserScript==
        console.log('fixture')
        """
        try Data(script.utf8).write(to: path)
        let item = try Addon.prepare(path, site: site)
        precondition(item.paths == ["https://shop.example.test/view*"])
        precondition(item.runsCode)
        let folder = try AddonDirectory(item)
        let copy = try Data(contentsOf: folder.url.appendingPathComponent("content.js"))
        precondition(copy == Data(script.utf8))
        precondition((try? Addon.prepare(path, site: URL(string:"https://badexample.test/")!)) == nil)
        for risk in ["@grant GM_xmlhttpRequest", "@grant none\n// @require https://other.test/x.js",
                     "@grant none\n// @exclude https://shop.example.test/private", "@run-at document-start", ""] {
            try Data(script.replacingOccurrences(of:"@grant none", with:risk).utf8).write(to:path)
            precondition((try? Addon.prepare(path, site: site)) == nil)
        }
        let manifest = dir.appendingPathComponent("manifest.json")
        let m = #"{"manifest_version":3,"name":"fixture","version":"1","content_scripts":[{"matches":["<all_urls>"],"css":["content.css"]}]}"#
        let css = dir.appendingPathComponent("content.css")
        try Data("p { color: green }".utf8).write(to:css)
        try Data(m.utf8).write(to:manifest)
        let local = try Addon.prepare(dir, site: site)
        precondition(local.paths == ["https://shop.example.test/*"] && !local.runsCode)
        for invalid in [m.replacingOccurrences(of:"content.css",with:"../outside.css"),
                        m.replacingOccurrences(of:"\"css\":",with:"\"world\":\"MAIN\",\"css\":"),
                        m.replacingOccurrences(of:"\"version\":",with:"\"permissions\":[\"tabs\"],\"version\":")] {
            try Data(invalid.utf8).write(to:manifest)
            precondition((try? Addon.prepare(dir, site:site)) == nil)
        }
        let builtin = try Addon.prepare(URL(fileURLWithPath:"Lens/Tools/Outline"),site:site)
        precondition(!builtin.runsCode && builtin.files.count == 1)
        let sample = try Addon.prepare(URL(fileURLWithPath:"examples/image-labels.user.js"),
                                       site:URL(string:"https://example.com/")!)
        precondition(sample.runsCode && sample.paths == ["https://example.com/*"])
        print("Addon parsing, constraints, selected host, resource packaging and fixtures OK")
    }
}
