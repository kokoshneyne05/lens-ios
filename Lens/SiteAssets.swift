import WebKit

struct AssetSource: Decodable, Identifiable {
    let id: Int
    let kind: String
    let title: String
    let count: Int?
    var label: String { kind == "cache" ? "Cache Storage" : "IndexedDB" }
}

private struct AssetSources: Decodable {
    let groups: [AssetSource]
    let warnings: [String]
}

private actor SiteAssetSink {
    private struct Block: Decodable {
        let path: String?
        let data: Data?
        let end: Bool?
    }
    private struct Packet: Decodable {
        let chunks: [Block]
        let skipped: Int
        let done: Bool
    }

    private var writer: AssetWriter?

    func begin(_ game: Game, _ progress: Progress) throws {
        writer = try AssetWriter(game) { progress.completedUnitCount = $0 }
    }

    func consume(_ json: String, origin: String) throws -> AssetBatch? {
        try Task.checkCancellation()
        guard let writer else { throw LensError("Сеанс импорта истёк.") }
        let packet = try JSONDecoder().decode(Packet.self,from:Data(json.utf8))
        for chunk in packet.chunks {
            if let path = chunk.path { try writer.start(path) }
            if let data = chunk.data { try writer.append(data) }
            if chunk.end == true { try writer.end() }
        }
        if packet.done { return try writer.finish(origin,skipped:packet.skipped) }
        return nil
    }
}

// One explicit selection, scoped to a single live document in the isolated world.
@MainActor
final class SiteAssets {
    private let session = UUID().uuidString
    private let script: String
    private let doc: UUID
    private let page: URL
    private let tab: BrowserTab

    init(_ tab: BrowserTab) throws {
        guard let url = tab.web.url, Documents.webPage(url,allowHTTP:false), tab.persistent,
              tab.preferences.downloads, let script = BrowserTab.tool("SiteAssets")
        else { throw LensError("Откройте HTTPS-страницу в обычной вкладке и включите загрузки.") }
        self.script = script
        self.tab = tab
        page = url
        doc = tab.documentID
    }

    private func send(_ action: String, _ id: Int = 0) async throws -> String {
        guard doc == tab.documentID, tab.web.url == page, tab.persistent, tab.preferences.downloads else {
            throw LensError("Страница изменилась. Откройте список заново.")
        }
        let result = try await tab.web.callAsyncJavaScript(script,
            arguments:["action":action,"session":session,"selection":id],in:nil,contentWorld:tab.world)
        guard doc == tab.documentID, tab.web.url == page, let json = result as? String else {
            throw LensError("Документ изменился во время чтения.")
        }
        return json
    }

    func list() async throws -> ([AssetSource],String) {
        let raw = try await send("list")
        let data = try JSONDecoder().decode(AssetSources.self,from:Data(raw.utf8))
        return (data.groups, data.warnings.joined(separator:" · "))
    }

    func close() async { _ = try? await send("close") }

    func save(_ source: AssetSource, game: Game, progress: Progress) async throws -> AssetBatch {
        let sink = SiteAssetSink()
        try await sink.begin(game,progress)
        _ = try await send("start",source.id)
        while true {
            try Task.checkCancellation()
            let json = try await send("read")
            if let batch = try await sink.consume(json,origin:source.label) { return batch }
        }
    }
}
