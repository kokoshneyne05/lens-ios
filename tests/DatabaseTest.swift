import Foundation

@main
struct DatabaseTest {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let site = URL(string:"https://site.test/")!
        var game = Game(name:"Тест",page:site)
        try GameFiles.write(game,root:root)
        let dir = GameFiles.directory(game,root:root)
        let html = "<html><iframe src=\"/games/foo/\"></iframe></html>"
        let script = "const caption = 'Игра';"
        let url = "https://site.test/games/foo/app.js"
        let cached: [[String:Any]] = [["role":"cache","cacheSlot":1,"name":"app.js","url":url,"text":script],
          ["role":"cache","cacheSlot":1,"name":"app.js","url":"https://site.test/games/%2e%2e/%2F/app.js","text":"ok"]]
        let payload:[String:Any] = [
            "kind":"snapshot","extended":true,"url":site.absoluteString,"html":html,
            "resources":[["url":url,"source":"script","frame":1]],
            "frames":[["id":1,"url":"https://site.test/games/foo/","html":"<canvas></canvas>"]],
            "cached":cached, "traffic":[["secret":"NEVER-COPY"]],
            "storage":["databases":[["name":"test","stores":["cards"]]],"caches":[["name":"static","urls":[url]]]]
        ]
        let data = try JSONSerialization.data(withJSONObject:payload)
        let page = try GameDatabase.save(String(decoding:data,as:UTF8.self),game:game,root:root)
        precondition(page.databases==1 && page.requests==1 && page.sources==4 && page.bytes > 1)
        let folder = GameDatabase.folder(page,game:game,root:root)
        for sub in ["Cache Storage/1/games/foo/003-app.js.txt","Frames/games/foo/002-index.html.txt",
                    "DOM/001-index.html.txt","Network/resources.json","IndexedDB/schema.json","Cache Storage/paths.json"] {
            precondition(fm.fileExists(atPath:folder.appendingPathComponent(sub).path),sub)
        }
        let reopened = try GameDatabase.reopen(page,game:game,section:"network",root:root)
        let json = try JSONSerialization.jsonObject(with:Data(reopened.json.utf8)) as! [String:Any]
        precondition(json["html"] as? String == html && json["archived"] as? Bool == true)
        precondition((json["cached"] as? [[String:Any]])?.first?["text"] as? String == script)
        precondition(!reopened.json.contains("NEVER-COPY") && reopened.documentID == nil)
        var malformed = payload
        malformed["frames"] = [["id":1,"url":"https://else.test/index","html":"unexpected"]]
        let invalid = String(decoding:try JSONSerialization.data(withJSONObject:malformed),as:UTF8.self)
        precondition((try? GameDatabase.save(invalid,game:game,root:root)) == nil)
        game.snapshots = [page]
        try GameFiles.write(game,root:root)
        precondition(GameFiles.read(root:root).first?.snapshots?.first?.id == page.id)
        let asset = dir.appendingPathComponent("payload.wasm")
        var binary = Data([0,97,115,109])
        binary.append(Data(repeating:0x1F,count:2_170_000))
        try binary.write(to:asset)
        let preview = try GameDatabase.preview(asset)
        precondition(preview.json.contains("WebAssembly") && preview.json.utf8.count < 50_000)
        try Data(script.utf8).write(to:dir.appendingPathComponent("game.js"))
        let text = try GameDatabase.preview(dir.appendingPathComponent("game.js"))
        precondition(text.json.contains("caption"))
        try fm.createSymbolicLink(at:dir.appendingPathComponent("ignored-link"),withDestinationURL:asset)
        let out = root.appendingPathComponent("export.zip")
        try StreamingZip.archiveDirectory(dir,to:out)
        if let destination = ProcessInfo.processInfo.environment["LENS_TEST_ZIP"] {
            try fm.copyItem(at:out,to:URL(fileURLWithPath:destination))
        }
        precondition((try? StreamingZip.archiveDirectory(dir,to:out)) == nil)
        let item = GameResource(id:"0",page:"",url:url,source:"script",transport:"h2",delivery:"",
            worker:false,bytes:15,transferred:nil,status:nil,duration:1,timestamp:1234)
        var large = [GameResource]()
        for idx in 0...50000 {
            large.append(GameResource(id:String(idx),page:item.page,url:url,source:item.source,transport:"h2",
                delivery:"",worker:false,bytes:15,transferred:nil,status:nil,duration:1,timestamp:1234))
        }
        GameFiles.merge(GameBatch(resources:large,limited:false),into:&game)
        precondition(game.resources.count == 50000 && game.limited)
        print("Database history, safe paths, cache and frames, binary preview, ZIP streaming and 50,000 records OK")
    }
}
