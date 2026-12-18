import Foundation

@main
struct LocalAssetsTest {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        var game = Game(name:"Игра",page:nil)
        try GameFiles.write(game,root:root)
        let dir = GameFiles.directory(game,root:root)
        precondition(GameFiles.destination("Ресурсы",in:dir,reserved:[]).lastPathComponent != "Ресурсы")
        for bad in ["","../no","/bad","a/../b","c:\\test","a//b","a\0b","a/./b","./x"] {
            precondition((try? AssetCatalog.validate(bad)) == nil)
        }
        let big = ProcessInfo.processInfo.environment["LENS_BIG_ASSETS"] == "1"
        let size = big ? 137 * 1024 * 1024 + 19 : 1_048_592
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let db = root.appendingPathComponent("Database")
        for folder in [first,second,db] {
            try fm.createDirectory(at:folder.appendingPathComponent("assets"),withIntermediateDirectories:true)
        }
        let text = """
        {"files":[["a.wasm",4],["content.pak",\(size)],["absent.bin",22],["icon.png",5]]}
        """
        try Data(text.utf8).write(to:first.appendingPathComponent("assets/install-manifest.json"))
        try Data([0,97,115,109]).write(to:first.appendingPathComponent("assets/a.wasm"))
        try Data([0,97,115,109]).write(to:second.appendingPathComponent("assets/a.wasm"))
        try Data([1]).write(to:second.appendingPathComponent("assets/icon.png"))
        let pack = second.appendingPathComponent("assets/content.pak")
        let sample = Data(repeating:0x45,count:1_048_576)
        try sample.write(to:pack)
        let file = try FileHandle(forWritingTo:pack)
        try file.seekToEnd()
        for _ in 1..<(size/sample.count) { try file.write(contentsOf:sample) }
        try file.write(contentsOf:sample.prefix(size%sample.count))
        try file.close()
        let z1 = root.appendingPathComponent("part1.zip")
        let z2 = root.appendingPathComponent("part2.zip")
        try StreamingZip.archiveDirectory(first,to:z1)
        try StreamingZip.archiveDirectory(second,to:z2)
        let writer = try AssetWriter(game,root:root)
        let batch = try writer.local([z1,z2],unzip:true)
        precondition(batch.files == 4 && batch.duplicates == 1)
        game.imports = [batch]
        let bad = root.appendingPathComponent("corrupt.zip")
        var data = try Data(contentsOf:z1)
        let range = data.range(of:Data([0,97,115,109]))!
        data[range.lowerBound] = 2
        try data.write(to:bad)
        precondition((try? AssetWriter(game,root:root).local([bad],unzip:true)) == nil)
        try Data(data.dropLast()).write(to:bad)
        precondition((try? AssetWriter(game,root:root).local([bad],unzip:true)) == nil)
        let unsafe = Data("../../../file".utf8)
        let target = Data("assets/a.wasm".utf8)
        precondition(unsafe.count == target.count)
        data = try Data(contentsOf:z1)
        while let r = data.range(of:target) { data.replaceSubrange(r,with:unsafe) }
        try data.write(to:bad)
        precondition((try? AssetWriter(game,root:root).local([bad],unzip:true)) == nil)
        let before = try fm.contentsOfDirectory(atPath:dir.deletingLastPathComponent().path)
        precondition(!before.contains(where:{$0.hasPrefix(".import-")}))
        let dbfile = Data("SQLite format 3\0sample".utf8)
        try dbfile.write(to:db.appendingPathComponent("game.db"))
        try Data([0,255,1]).write(to:db.appendingPathComponent("game.db-wal"))
        try Data([0,0,0,0]).write(to:db.appendingPathComponent("assets/a.wasm"))
        let more = try AssetWriter(game,root:root).local([db],unzip:false)
        game.imports?.append(more)
        try GameFiles.write(game,root:root)
        let saved = GameFiles.read(root:root).first!
        let index = try AssetCatalog.read(saved,root:root)
        precondition(index.files.count == 7 && index.bytes == saved.totalBytes)
        precondition(index.files.contains(where:{$0.path == "_versions/1/assets/a.wasm"}))
        precondition(index.check.matched == 2 && index.check.total == 4)
        precondition(index.check.missing == ["assets/absent.bin"] && index.check.wrongSize == ["assets/icon.png"])
        let output = try index.archive(saved,root:root)
        defer { try? fm.removeItem(at:output.deletingLastPathComponent()) }
        if let location = ProcessInfo.processInfo.environment["LENS_ASSETS_ZIP"] {
            try fm.copyItem(at:output,to:URL(fileURLWithPath:location))
        }
        var copy = Game(name:"Copy",page:nil)
        try GameFiles.write(copy,root:root)
        let restored = try AssetWriter(copy,root:root).local([output],unzip:true)
        copy.imports = [restored]
        let fresh = try AssetCatalog.read(copy,root:root)
        precondition(index.files.map(\.path) == fresh.files.map(\.path))
        for (lhs,rhs) in zip(index.files,fresh.files) {
            precondition(lhs.crc32 == rhs.crc32)
            precondition(fm.contentsEqual(atPath:lhs.file(in:saved,root:root).path,andPath:rhs.file(in:copy,root:root).path))
        }
        let origin = URL(string:"https://lab.test/")!
        let asset: [String:Any] = ["WebResourceURL":"https://lab.test/play/main.js?sig=HIDDEN",
                                   "WebResourceData":Data("hello".utf8),"WebResourceResponse":Data("HIDDEN".utf8)]
        let other: [String:Any] = ["WebResourceURL":"https://other.test/x.js","WebResourceData":Data("other".utf8)]
        let subframe: [String:Any] = ["WebMainResource":["WebResourceURL":"https://lab.test/play/"],
                                       "WebSubresources":[asset,other]]
        let node: [String:Any] = ["WebMainResource":["WebResourceURL":origin.absoluteString],
                                   "WebSubframeArchives":[subframe]]
        let plist = try PropertyListSerialization.data(fromPropertyList:node,format:.binary,options:0)
        let web = try AssetWriter(copy,root:root).pageFiles(plist,page:origin)
        precondition(web.files == 1 && web.skipped == 1 && web.bytes == 5)
        let webFile = AssetCatalog.directory(web.id,copy,root).appendingPathComponent("files/play/main.js")
        let bytes = try Data(contentsOf:webFile)
        precondition(bytes == Data("hello".utf8))
        let modified = index.files.first(where:{$0.path == "assets/a.wasm"})!.file(in:saved,root:root)
        try Data([1,2,3,4]).write(to:modified)
        precondition((try? index.archive(saved,root:root)) == nil)
        print("ZIP parts, DB folder, CRC, path safety, manifest, conflicts and round trip OK, \(index.bytes) bytes")
    }
}
