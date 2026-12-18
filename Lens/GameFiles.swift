import Foundation

struct Game: Codable, Identifiable {
    let id: UUID
    let name: String
    let page: String
    var files: [GameFile] = []
    var resources: [GameResource] = []
    var limited = false
    var snapshots: [SavedGamePage]?
    var imports: [AssetBatch]?


    init(name: String, page: URL?) {
        self.id = UUID()
        self.name = GameFiles.safeName(name, fallback: "Игра")
        self.page = GameFiles.source(page)
    }
}

struct AssetBatch: Codable, Identifiable {
    let id: UUID
    let created: Date
    let origin: String
    let files: Int
    let bytes: Int64
    let skipped: Int
    let duplicates: Int
}

struct GameFile: Codable, Identifiable {
    var id = UUID()
    let filename: String
    let page: String
    let original: String
    let final: String
    let redirects: [String]
    let method: String
    let mime: String
    let bytes: Int64
    var saved = Date()
}

// Intentionally omit response bodies, headers, query strings and cookies.
struct GameResource: Codable, Identifiable {
    let id: String
    let page: String
    let url: String
    let source: String
    let transport: String
    let delivery: String
    let worker: Bool
    let bytes: Int64?
    let transferred: Int64?
    let status: Int?
    let duration: Int
    let timestamp: Double
}

struct SavedGamePage: Codable, Identifiable {
    let id: UUID
    let created: Date
    let page: String
    let requests: Int
    let sources: Int
    let databases: Int
    let bytes: Int64
}

struct GameBatch: Decodable {
    var revisions: [String:String]? = nil
    let resources: [GameResource]
    let limited: Bool
}

enum GameFiles {
    static let maximum = 50000
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LensGames", isDirectory: true)
    }

    static func canDownload(_ url: URL, allowHTTP: Bool) -> Bool {
        Documents.webPage(url, allowHTTP: allowHTTP) || url.scheme == "blob"
    }

    static func source(_ url: URL?) -> String {
        guard let url else { return "" }
        if url.scheme == "blob" { return "blob:" }
        return Documents.webPage(url, allowHTTP: true) ? Documents.redacted(url) : ""
    }

    static func safeName(_ input: String, fallback: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let cleaned = input.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        for char in cleaned {
            if result.utf8.count + char.utf8.count > 140 { break }
            result.append(char)
        }
        return result.isEmpty ? fallback : result
    }

    static func directory(_ game: Game, root: URL = root) -> URL {
        root.appendingPathComponent(game.id.uuidString, isDirectory: true)
            .appendingPathComponent(safeName(game.name, fallback: "Игра"), isDirectory: true)
    }

    static func destination(_ filename: String, in directory: URL, reserved: Set<String>) -> URL {
        let name = safeName(filename, fallback: "download.bin")
        let path = name as NSString
        let ext = path.pathExtension.isEmpty ? "" : "." + path.pathExtension
        var n = 1
        while true {
            let item = n == 1 ? name : path.deletingPathExtension + " (\(n))" + ext
            let url = directory.appendingPathComponent(item)
            if item.lowercased() != "manifest.json", item.lowercased() != "база", item.lowercased() != "ресурсы", !reserved.contains(item.lowercased()),
               !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    static func merge(_ batch: GameBatch, into game: inout Game) {
        var seen = Set(game.resources.map(\.id))
        if batch.limited { game.limited = true }
        for item in batch.resources where seen.insert(item.id).inserted {
            if game.resources.count >= maximum { game.limited = true; break }
            game.resources.append(item)
        }
    }

    static func write(_ game: Game, root: URL = root) throws {
        let directory = directory(game, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var folder = root
        var props = URLResourceValues()
        props.isExcludedFromBackup = true
        try folder.setResourceValues(props)
        #endif
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(game).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }

    static func read(root: URL = root) -> [Game] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { base -> Game? in
            guard let uuid = UUID(uuidString: base.lastPathComponent),
                  let folders = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            else { return nil }
            for folder in folders {
                if let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                   let game = try? decoder.decode(Game.self, from: data), game.id == uuid,
                   game.name == folder.lastPathComponent { return game }
            }
            return nil
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

extension Game {
    var totalBytes: Int64 {
        let pages = (snapshots ?? []).reduce(Int64(0)) { $0 + $1.bytes }
        let assets = (imports ?? []).reduce(pages) { $0 + $1.bytes }
        return files.reduce(assets) { $0 + max(0, $1.bytes) }
    }
    // Folder upload may require both the coordinator's temporary archive and a share copy.
    var exportEstimate: Int64 { totalBytes * 2 + 1_048_576 }
}
