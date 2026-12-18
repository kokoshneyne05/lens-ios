import Foundation

struct AssetRecord: Codable, Identifiable {
    let path: String
    let bytes: Int64
    let crc32: String
    let batch: UUID
    var id: String { path }
    var key: String { path.precomposedStringWithCanonicalMapping.lowercased() }
    var isHTML: Bool { ["html","htm"].contains((path as NSString).pathExtension.lowercased()) }
    func file(in game: Game, root: URL = GameFiles.root) -> URL {
        AssetCatalog.directory(batch, game, root).appendingPathComponent("files").appendingPathComponent(path)
    }
}

struct AssetCheck: Codable {
    var matched = 0
    var missing: [String] = []
    var wrongSize: [String] = []
    var unreadable: [String] = []
    var manifests = 0
    var total: Int { matched + missing.count + wrongSize.count }
}

struct AssetCatalog: Codable {
    var format = "lens.assets/1"
    var files: [AssetRecord] = []
    var check = AssetCheck()
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    static func directory(_ id: UUID, _ game: Game, _ root: URL = GameFiles.root) -> URL {
        GameFiles.directory(game,root:root).appendingPathComponent("Ресурсы",isDirectory:true)
            .appendingPathComponent(id.uuidString,isDirectory:true)
    }

    static func validate(_ path: String) throws {
        let segments = path.split(separator:"/",omittingEmptySubsequences:false)
        guard !path.isEmpty, path.utf8.count <= 700, segments.count <= 80,
              path.rangeOfCharacter(from:.controlCharacters) == nil,
              !path.contains("\\"), !path.contains(":"),
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 })
        else { throw LensError("Недопустимый путь файла. Проверьте вложенность, имя и содержимое ZIP.") }
    }

    static func read(_ game: Game, root: URL = GameFiles.root, verify: Bool = true) throws -> AssetCatalog {
        var result = AssetCatalog()
        for batch in game.imports ?? [] {
            try Task.checkCancellation()
            let folder = directory(batch.id,game,root)
            let data = try Data(contentsOf:folder.appendingPathComponent("index.json"))
            let entries = try JSONDecoder().decode([AssetRecord].self,from:data)
            guard entries.count == batch.files else { throw LensError("Нарушена целостность указателя файлов.") }
            for item in entries {
                try validate(item.path)
                guard item.batch == batch.id else { throw LensError("Повреждена запись импорта.") }
                result.files.append(item)
            }
        }
        result.files.sort { $0.path < $1.path }
        if verify { try result.compareManifests(game,root:root) }
        return result
    }

    private struct Manifest: Decodable {
        let files: [Item]
        struct Item: Decodable {
            let path: String
            let length: Int64
            init(from decoder: Decoder) throws {
                var row = try decoder.unkeyedContainer()
                path = try row.decode(String.self)
                length = try row.decode(Int64.self)
                try AssetCatalog.validate(path)
                guard length >= 0 else { throw LensError("Ошибка размера в манифесте.") }
            }
        }
    }

    private mutating func compareManifests(_ game: Game, root: URL) throws {
        let sizes = Dictionary(files.map { ($0.path,$0.bytes) },uniquingKeysWith:{ a,_ in a })
        for entry in files where (entry.path as NSString).lastPathComponent == "install-manifest.json" {
            try Task.checkCancellation()
            let file = entry.file(in:game,root:root)
            guard entry.bytes <= 32*1024*1024,
                  let data = try? Data(contentsOf:file,options:.mappedIfSafe),
                  let manifest = try? JSONDecoder().decode(Manifest.self,from:data), !manifest.files.isEmpty else {
                check.unreadable.append(entry.path)
                continue
            }
            check.manifests += 1
            let prefix = String(entry.path.dropLast("install-manifest.json".count))
            for row in manifest.files {
                let key = prefix + row.path
                guard let size = sizes[key] else { check.missing.append(key); continue }
                if size == row.length { check.matched += 1 } else { check.wrongSize.append(key) }
            }
        }
    }

    func archive(_ game: Game, root: URL = GameFiles.root,
                 progress: (Int64) -> Void = { _ in }) throws -> URL {
        guard !files.isEmpty else { throw LensError("Пока нет локальных файлов.") }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let view = temp.appendingPathComponent("export")
        let folder = view.appendingPathComponent("files")
        let output = temp.appendingPathComponent(game.name + ".zip")
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            defer { try? fm.removeItem(at:view) }
            for item in files {
                try Task.checkCancellation()
                try Self.validate(item.path)
                let file = item.file(in:game,root:root)
                let values = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == Int(item.bytes)
                else { throw LensError("У файла изменился размер или тип. Откройте список заново.") }
                let destination = folder.appendingPathComponent(item.path)
                try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                // Snapshot immutable files without duplicating their contents on the same volume.
                do { try fm.linkItem(at:file,to:destination) }
                catch { try fm.copyItem(at:file,to:destination) }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            try encoder.encode(self).write(to:view.appendingPathComponent("index.json"),options:.atomic)
            let expected = Dictionary(files.map { ("files/" + $0.path,$0.crc32) },uniquingKeysWith:{ a,_ in a })
            try StreamingZip.archiveDirectory(view,to:output,checksums:expected,progress:progress)
            return output
        } catch {
            try? fm.removeItem(at:temp)
            throw error
        }
    }
}

// One writer per import. Files become visible together, after all checks succeed.
// The caller serializes access and commits the small game manifest on the main actor.
final class AssetWriter {
    private let game: Game
    private let root: URL
    private let id = UUID()
    private let staging: URL
    private let fm = FileManager.default
    private var known: [String:AssetRecord] = [:]
    private var added: [AssetRecord] = []
    private var current: FileHandle?
    private var currentPath = ""
    private var checksum = UInt32.max
    private var length: Int64 = 0
    private var duplicates = 0
    private var bytes: Int64 = 0
    private let progress: (Int64) -> Void
    private var incoming: URL { staging.appendingPathComponent("incoming") }

    init(_ game: Game, root: URL = GameFiles.root, progress: @escaping (Int64) -> Void = { _ in }) throws {
        self.game = game
        self.root = root
        self.progress = progress
        let base = GameFiles.directory(game,root:root)
        staging = base.deletingLastPathComponent().appendingPathComponent(".import-" + id.uuidString)
        let index = try AssetCatalog.read(game,root:root,verify:false)
        for file in index.files { known[file.key] = file }
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
    }

    deinit { cancel() }

    func cancel() {
        try? current?.close()
        current = nil
        try? fm.removeItem(at:staging)
    }

    func start(_ path: String) throws {
        try Task.checkCancellation()
        try AssetCatalog.validate(path)
        guard current == nil, !fm.fileExists(atPath:incoming.path),
              fm.createFile(atPath:incoming.path,contents:nil) else { throw LensError("Не удалось создать файл.") }
        current = try FileHandle(forWritingTo:incoming)
        currentPath = path
        checksum = .max
        length = 0
    }

    func append(_ chunk: Data) throws {
        try Task.checkCancellation()
        guard let current else { throw LensError("Ошибка порядка блоков.") }
        chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for b in bytes {
                checksum = StreamingZip.crcTable[Int((checksum ^ UInt32(b)) & 255)] ^ (checksum >> 8)
            }
        }
        try current.write(contentsOf:chunk)
        length += Int64(chunk.count)
        progress(bytes + length)
    }

    func end(crc: UInt32? = nil) throws {
        try Task.checkCancellation()
        guard let current else { throw LensError("Файл ещё не открыт.") }
        try current.close()
        self.current = nil
        if let crc, crc != ~checksum { throw LensError("Ошибка CRC32 в ZIP. Файл повреждён.") }
        let hash = String(format:"%08x",~checksum)
        var path = currentPath
        var n = 0
        while let prior = known[path.precomposedStringWithCanonicalMapping.lowercased()] {
            let original = prior.batch == id ? staging.appendingPathComponent("files").appendingPathComponent(prior.path)
                                              : prior.file(in:game,root:root)
            if prior.bytes == length && prior.crc32 == hash && fm.contentsEqual(atPath:incoming.path,andPath:original.path) {
                try fm.removeItem(at:incoming)
                duplicates += 1
                return
            }
            n += 1
            path = "_versions/\(n)/" + currentPath
            try AssetCatalog.validate(path)
        }
        let record = AssetRecord(path:path,bytes:length,crc32:hash,batch:id)
        let destination = staging.appendingPathComponent("files").appendingPathComponent(path)
        try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.moveItem(at:incoming,to:destination)
        bytes += length
        added.append(record)
        known[record.key] = record
    }

    func finish(_ origin: String, skipped: Int = 0) throws -> AssetBatch {
        try Task.checkCancellation()
        guard current == nil else { throw LensError("Последний файл передан не полностью.") }
        guard !added.isEmpty else {
            throw LensError("Новых файлов нет. Уже сохранено \(duplicates), пропущено \(skipped).")
        }
        let index = try JSONEncoder().encode(added)
        try index.write(to:staging.appendingPathComponent("index.json"),options:.atomic)
        let target = AssetCatalog.directory(id,game,root)
        let parent = target.deletingLastPathComponent()
        if !fm.fileExists(atPath:parent.path) {
            try fm.createDirectory(at:parent,withIntermediateDirectories:false)
        }
        let values = try parent.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw LensError("Проверьте папку «Ресурсы».") }
        try fm.moveItem(at:staging,to:target)
        return AssetBatch(id:id,created:Date(),origin:origin,files:added.count,bytes:bytes,
                          skipped:skipped,duplicates:duplicates)
    }

    func copy(_ input: FileHandle, path: String, length: UInt64, crc: UInt32? = nil) throws {
        try start(path)
        var remaining = length
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining,1_048_576))
            #if canImport(ObjectiveC)
            let data = try autoreleasepool { try input.read(upToCount:count) }
            #else
            let data = try input.read(upToCount:count)
            #endif
            guard let data, !data.isEmpty else { throw LensError("Файл обрывается раньше ожидаемого.") }
            try append(data)
            remaining -= UInt64(data.count)
        }
        try end(crc:crc)
    }

    private func importFile(_ file: URL, path: String, unzip: Bool) throws {
        let values = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let length = values.fileSize, length >= 0 else { throw LensError("Выберите обычные файлы без ссылок.") }
        let input = try FileHandle(forReadingFrom:file)
        defer { try? input.close() }
        if unzip { try StoredArchive.unpack(input,into:self) }
        else { try copy(input,path:path,length:UInt64(length)) }
    }

    func local(_ urls: [URL], unzip: Bool) throws -> AssetBatch {
        for url in urls {
            try Task.checkCancellation()
            #if os(iOS)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            #endif
            let type = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard url.isFileURL, type.isSymbolicLink != true else { throw LensError("Ссылки не импортируются.") }
            if type.isDirectory != true {
                try importFile(url,path:url.lastPathComponent,unzip:unzip)
                continue
            }
            var issue: Error?
            let prefix = url.standardizedFileURL.path + "/"
            guard !unzip, let walker = fm.enumerator(at:url,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],
                errorHandler:{ _,err in issue = err; return false }) else { throw LensError("Папка недоступна.") }
            for case let file as URL in walker {
                try Task.checkCancellation()
                let attrs = try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(prefix), attrs.isSymbolicLink != true else { throw LensError("В папке обнаружена ссылка.") }
                if attrs.isDirectory == true { continue }
                try importFile(file,path:String(path.dropFirst(prefix.count)),unzip:false)
            }
            if let issue { throw issue }
        }
        return try finish(unzip ? "Части ZIP" : "Файлы")
    }
}

extension AssetWriter {
    // Parse only the plist WebKit just created. Never decode archived response objects,
    // execute page code or persist serialized HTTP headers, cookies or form contents.
    func pageFiles(_ archive: Data, page: URL) throws -> AssetBatch {
        typealias Object = [String:Any]
        guard let document = try PropertyListSerialization.propertyList(from:archive,format:nil) as? Object,
              Documents.webPage(page,allowHTTP:false) else { throw LensError("WebKit не создал снимок ресурсов.") }
        var skipped = 0
        let formats: Set<String> = [
            "css","js","mjs","wasm","bin","data","mem","pck","pak","bundle","assets","unityweb","unity3d","res",
            "png","jpg","jpeg","webp","avif","gif","ico","woff","woff2","ttf","otf","mp3","ogg","wav","mp4","webm",
            "ktx","ktx2","shader","glb","gltf","atlas","dds","dat","br","gz"
        ]
        let sensitive: Set<String> = ["session","account","api","token","auth","login","cookie","password","secret","profile"]
        func visit(_ node: Object) throws {
            try Task.checkCancellation()
            guard let main = node["WebMainResource"] as? Object,
                  let text = main["WebResourceURL"] as? String, let frame = URL(string:text),
                  Documents.sameOrigin(page,frame) else { skipped += 1; return }
            for item in node["WebSubresources"] as? [Object] ?? [] {
                guard let address = item["WebResourceURL"] as? String, let url = URL(string:address),
                      Documents.sameOrigin(page,url),
                      let data = item["WebResourceData"] as? Data,
                      (item["WebResourceMIMEType"] as? String)?.lowercased() != "text/html",
                      formats.contains(url.pathExtension.lowercased()) || url.lastPathComponent == "install-manifest.json"
                else { skipped += 1; continue }
                let path = String(url.path.drop(while:{$0 == "/"}))
                let pieces = path.lowercased().components(separatedBy:CharacterSet(charactersIn:"/._-"))
                guard sensitive.isDisjoint(with:pieces), (try? AssetCatalog.validate(path)) != nil else { skipped += 1; continue }
                try start(path)
                for i in stride(from:0,to:data.count,by:1_048_576) {
                    try append(data.subdata(in:i..<min(data.count,i+1_048_576)))
                }
                try end()
            }
            for child in node["WebSubframeArchives"] as? [Object] ?? [] { try visit(child) }
        }
        try visit(document)
        return try finish("Ресурсы WebKit",skipped:skipped)
    }
}
