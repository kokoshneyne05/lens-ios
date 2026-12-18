import Foundation

// All disk names come from normalized paths or UUIDs. No resource URL is ever requested here.
enum GameDatabase {
    typealias Object = [String:Any]
    private static let fm = FileManager.default
    private static let index = "snapshot.json"
    private static let network = "Network/resources.json"
    private static let stores = "IndexedDB/schema.json"
    private static let cacheList = "Cache Storage/paths.json"
    private static let maxBytes = 48_000_000

    static func folder(_ page: SavedGamePage, game: Game, root: URL = GameFiles.root) -> URL {
        GameFiles.directory(game, root:root).appendingPathComponent("База",isDirectory:true)
            .appendingPathComponent(page.id.uuidString,isDirectory:true)
    }

    private static func component(_ name: String) -> String {
        // Restrict path depth and UTF-8 length on APFS. Keep the original URL in the index.
        let safe = GameFiles.safeName(name, fallback:"_")
        return String(safe.unicodeScalars.prefix(20).map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || "_-.".unicodeScalars.contains(scalar) {
                return Character(String(scalar))
            }
            return "_"
        })
    }

    private static func filename(_ raw: String, kind: String, ordinal: Int) -> String {
        let path = URLComponents(string:raw)?.percentEncodedPath ?? ""
        var parts = path.split(separator:"/").map { component(String($0).removingPercentEncoding ?? String($0)) }
        let name = path.hasSuffix("/") ? "index.html" : (parts.popLast() ?? "index.html")
        let tail = String(format:"%03d-",ordinal) + name + ".txt"
        return ([kind] + Array(parts.prefix(4)) + [tail]).joined(separator:"/")
    }

    static func save(_ payload: String, game: Game, root: URL = GameFiles.root) throws -> SavedGamePage {
        guard payload.utf8.count <= maxBytes,
              var snapshot = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Object,
              snapshot["kind"] as? String == "snapshot", snapshot["extended"] as? Bool == true,
              let raw = snapshot["url"] as? String, let url = URL(string: raw),
              Documents.webPage(url, allowHTTP:true), let html = snapshot.removeValue(forKey:"html") as? String,
              var frames = snapshot["frames"] as? [Object], frames.count <= 16,
              var cached = snapshot["cached"] as? [Object], cached.count <= 60,
              let entries = snapshot.removeValue(forKey:"resources") as? [Object], entries.count <= 24000
        else { throw LensError("Не удалось сохранить снимок. Проверьте размер и состав данных.") }

        // A temporary sibling allows a complete snapshot to appear in a single rename.
        let gameDir = GameFiles.directory(game,root:root)
        let base = gameDir.appendingPathComponent("База",isDirectory:true)
        guard fm.fileExists(atPath:gameDir.path) else { throw LensError("Папка игры удалена.") }
        if !fm.fileExists(atPath:base.path) { try fm.createDirectory(at:base,withIntermediateDirectories:false) }
        guard try base.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]).isDirectory == true,
              try base.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw LensError("В папке игры уже есть файл с именем «База».") }
        let id = UUID()
        let temporary = gameDir.deletingLastPathComponent().appendingPathComponent(".staging-" + id.uuidString)
        try fm.createDirectory(at:temporary,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:temporary) }
        var bytes = 0
        var texts = 0
        func put(_ path: String, _ bytesToWrite: Data) throws {
            try Task.checkCancellation()
            let file = temporary.appendingPathComponent(path)
            bytes += bytesToWrite.count
            guard bytes <= maxBytes, file.standardizedFileURL.path.hasPrefix(temporary.path + "/"),
                  !fm.fileExists(atPath:file.path) else { throw LensError("Ошибка размера или пути снимка.") }
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            #if os(iOS)
            try bytesToWrite.write(to:file,options:[.atomic,.completeFileProtection])
            #else
            try bytesToWrite.write(to:file,options:.atomic)
            #endif
        }
        func json(_ path: String, _ value: Any) throws {
            try put(path,JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes))
        }
        func putText(_ text: String, _ rawURL: String, _ category: String) throws -> String {
            texts += 1
            let name = filename(rawURL,kind:category,ordinal:texts)
            try put(name,Data(text.utf8))
            return name
        }
        let origin = GameFiles.source(url)
        snapshot["url"] = origin
        snapshot["archived"] = true
        snapshot.removeValue(forKey:"traffic")
        snapshot["localDocument"] = try putText(html,origin,"DOM")
        for i in frames.indices {
            if let text = frames[i].removeValue(forKey:"html") as? String {
                guard let path = frames[i]["url"] as? String, let target = URL(string:path),
                      Documents.sameOrigin(url,target) else { throw LensError("Изменился источник фрейма.") }
                frames[i]["localDocument"] = try putText(text,GameFiles.source(target),"Frames")
            }
        }
        for i in cached.indices {
            guard let text = cached[i].removeValue(forKey:"text") as? String,
                  let path = cached[i]["url"] as? String, let target = URL(string:path),
                  Documents.sameOrigin(url,target) else { throw LensError("Изменился источник ресурса кэша.") }
            let slot = cached[i]["cacheSlot"] as? Int ?? 0
            let prefix = "Cache Storage/" + String(min(32,max(0,slot)))
            cached[i]["localDocument"] = try putText(text,GameFiles.source(target),prefix)
        }
        snapshot["frames"] = frames
        snapshot["cached"] = cached
        var storage = snapshot["storage"] as? Object ?? [:]
        let schemas = storage.removeValue(forKey:"databases") as? [Object] ?? []
        let caches = storage.removeValue(forKey:"caches") as? [Object] ?? []
        snapshot["storage"] = storage
        try json(network,entries)
        try json(stores,schemas)
        try json(cacheList,caches)
        snapshot["created"] = ISO8601DateFormatter().string(from:Date())
        try json(index,snapshot)
        let saved = SavedGamePage(id:id,created:Date(),page:origin,requests:entries.count,
                                  sources:texts,databases:schemas.count,bytes:Int64(bytes))
        try fm.moveItem(at:temporary,to:folder(saved,game:game,root:root))
        return saved
    }

    static func reopen(_ page: SavedGamePage, game: Game, section: String, root: URL = GameFiles.root) throws -> Inspection {
        let dir = folder(page,game:game,root:root)
        var remaining = maxBytes
        func read(_ path: String) throws -> Data {
            let file = dir.appendingPathComponent(path).standardizedFileURL
            let parent = dir.resolvingSymlinksInPath().path + "/"
            guard !path.hasPrefix("/"), !path.split(separator:"/").contains(".."),
                  file.resolvingSymlinksInPath().path.hasPrefix(parent),
                  try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {
                throw LensError("Недопустимый путь в снимке.")
            }
            let stream = try FileHandle(forReadingFrom:file)
            defer { try? stream.close() }
            let data = try stream.read(upToCount:remaining+1) ?? Data()
            remaining -= data.count
            guard remaining >= 0 else { throw LensError("Снимок слишком большой.") }
            return data
        }
        func body(_ item: inout Object, _ field: String) throws {
            guard let path = item.removeValue(forKey:"localDocument") as? String else { return }
            let data = try read(path)
            guard let text = String(data:data,encoding:.utf8) else { throw LensError("Повреждён текст снимка.") }
            item[field] = text
        }
        guard var snapshot = try JSONSerialization.jsonObject(with:read(index)) as? Object,
              snapshot["kind"] as? String == "snapshot", var frames = snapshot["frames"] as? [Object],
              var cached = snapshot["cached"] as? [Object], frames.count <= 16, cached.count <= 60,
              var storage = snapshot["storage"] as? Object else { throw LensError("Повреждён индекс снимка.") }
        try body(&snapshot,"html")
        for i in frames.indices { try body(&frames[i],"html") }
        for i in cached.indices { try body(&cached[i],"text") }
        storage["databases"] = try JSONSerialization.jsonObject(with:read(stores))
        storage["caches"] = try JSONSerialization.jsonObject(with:read(cacheList))
        snapshot["frames"] = frames
        snapshot["cached"] = cached
        snapshot["resources"] = try JSONSerialization.jsonObject(with:read(network))
        snapshot["storage"] = storage
        snapshot["archived"] = true
        let data = try JSONSerialization.data(withJSONObject:snapshot,options:.withoutEscapingSlashes)
        return Inspection(json:String(decoding:data,as:UTF8.self),section:section)
    }

    static func preview(_ file: URL) throws -> Inspection {
        // Never open downloaded HTML, native executables or game packages in a live web view.
        let values = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw LensError("Файл недоступен.") }
        let stream = try FileHandle(forReadingFrom:file)
        defer { try? stream.close() }
        let prefix = try stream.read(upToCount:4096) ?? Data()
        let size = values.fileSize ?? prefix.count
        if prefix.starts(with:[0x50,0x4b,0x03,0x04]), size <= 24_000_000 {
            var data = prefix
            if let rest = try stream.read(upToCount:24_000_001-prefix.count) { data.append(rest) }
            guard data.count == size else { throw LensError("Изменился размер ZIP.") }
            return try Inspection(files:[Source(name:file.lastPathComponent,text:data.base64EncodedString(),role:"assetszip")])
        }
        if size <= 12_000_000 && !prefix.contains(0) {
            var data = prefix
            if let tail = try stream.read(upToCount:12_000_001-prefix.count) { data.append(tail) }
            if data.count == size, let text = String(data:data,encoding:.utf8), !text.contains("\0") {
                return try Inspection(files:[Source(name:file.lastPathComponent,text:text)],section:"code")
            }
        }
        let formats: [([UInt8],String)] = [
            (Array("SQLite format 3".utf8),"SQLite"),([0,97,115,109],"WebAssembly"),([80,75,3,4],"ZIP"),([31,139],"Gzip"),
            ([127,69,76,70],"ELF"),([77,90],"MZ"),([207,250,237,254],"Mach-O"),
            (Array("UnityFS".utf8),"UnityFS"),([137,80,78,71],"PNG")
        ]
        let kind = formats.first(where:{ prefix.starts(with:$0.0) })?.1 ?? "Двоичный или крупный файл"
        var lines = [kind + " · \(size) Б", "Начало файла · \(prefix.count) Б. Полный код не проверен.", ""]
        let bytes = Array(prefix)
        for start in stride(from:0,to:bytes.count,by:16) {
            let part = bytes[start..<min(start+16,bytes.count)]
            let hex = part.map { String(format:"%02X",$0) }.joined(separator:" ")
            let ascii = part.map { (32...126).contains($0) ? String(UnicodeScalar($0)) : "." }.joined()
            lines.append(String(format:"%08X  ",start) + hex + "  " + ascii)
        }
        return try Inspection(files:[Source(name:"Первые байты.txt",text:lines.joined(separator:"\n"))],section:"code")
    }
}
