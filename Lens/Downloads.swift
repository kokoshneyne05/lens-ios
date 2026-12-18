import SwiftUI
import WebKit

@MainActor
final class Transfer: Identifiable {
    let id = UUID()
    let download: WKDownload
    let page: String
    let allowHTTP: Bool
    let automatic: Bool
    let document: UUID
    weak var owner: BrowserTab?
    var gameID: UUID?
    var redirects: [String] = []
    var file: URL?
    var response: URLResponse?
    var name = "Файл"
    var reply: (@MainActor @Sendable (URL?) -> Void)?

    init(_ download: WKDownload, tab: BrowserTab) {
        self.download = download
        document = tab.documentID
        page = GameFiles.source(tab.web.url)
        allowHTTP = tab.preferences.allowHTTP
        automatic = tab.trackingGame
        owner = tab
        gameID = tab.selectedGame
    }

    func respond(_ url: URL?) {
        let callback = reply
        reply = nil
        callback?(url)
    }
}

@MainActor
final class GameLibrary: NSObject, ObservableObject, WKDownloadDelegate {
    static let shared = GameLibrary()
    @Published private(set) var games = GameFiles.read()
    @Published private(set) var transfers: [Transfer] = []
    @Published var notice: String?

    func game(_ id: UUID?) -> Game? { games.first { $0.id == id } }

    func store(_ game: Game) throws {
        try GameFiles.write(game)
        if let index = games.firstIndex(where: { $0.id == game.id }) { games[index] = game }
        else { games.insert(game, at: 0) }
    }

    func remove(_ game: Game) throws {
        guard !transfers.contains(where: { $0.gameID == game.id }) else {
            throw LensError("Сначала завершите загрузки.")
        }
        try FileManager.default.removeItem(at: GameFiles.directory(game).deletingLastPathComponent())
        games.removeAll { $0.id == game.id }
    }

    func track(_ download: WKDownload, tab: BrowserTab) {
        let entry = Transfer(download, tab: tab)
        transfers.append(entry)
        download.delegate = self
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        guard let entry = transfers.first(where: { $0.download === download }), let url = request.url,
              Documents.webPage(url, allowHTTP: entry.allowHTTP), entry.redirects.count < 15 else {
            decisionHandler(.cancel)
            return
        }
        entry.redirects.append(GameFiles.source(url))
        decisionHandler(.allow)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard let entry = transfers.first(where: { $0.download === download }),
              let tab = entry.owner, tab.preferences.downloads,
              let url = response.url ?? download.originalRequest?.url,
              GameFiles.canDownload(url, allowHTTP: entry.allowHTTP) else {
            transfers.removeAll { $0.download === download }
            completionHandler(nil)
            return
        }
        entry.name = GameFiles.safeName(suggestedFilename, fallback: "download.bin")
        entry.reply = completionHandler
        entry.response = response
        if entry.automatic && tab.trackingGame && entry.gameID == tab.selectedGame && game(entry.gameID) != nil {
            accept(entry)
        }
        else if tab.pendingFile == nil { tab.pendingFile = entry }
        else { cancel(entry) }
    }

    func accept(_ item: Transfer) {
        guard let tab = item.owner, item.reply != nil else { cancel(item); return }
        do {
            let folder: Game
            if let current = game(item.gameID) { folder = current }
            else {
                let name = tab.web.url?.host ?? "Загрузки"
                folder = games.first(where: { $0.name == name }) ?? Game(name: name, page: tab.web.url)
                try store(folder)
                tab.selectedGame = folder.id
                item.gameID = folder.id
            }
            let reserved = Set(transfers.filter { $0.gameID == folder.id }.compactMap { $0.file?.lastPathComponent.lowercased() })
            let target = GameFiles.destination(item.name, in: GameFiles.directory(folder), reserved: reserved)
            item.file = target
            item.respond(target)
            objectWillChange.send()
        } catch { tab.message = error.localizedDescription; cancel(item) }
    }

    func cancel(_ item: Transfer) {
        if item.owner?.pendingFile === item { item.owner?.pendingFile = nil }
        transfers.removeAll { $0 === item }
        if item.reply != nil { item.respond(nil) }
        else {
            let partial = item.file
            item.download.cancel { _ in
                if let partial { try? FileManager.default.removeItem(at: partial) }
            }
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        defer { transfers.removeAll { $0.download === download } }
        guard let item = transfers.first(where: { $0.download === download }),
              let url = item.file, var folder = game(item.gameID) else { return }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        folder.files.append(GameFile(filename: url.lastPathComponent, page: item.page,
            original: GameFiles.source(download.originalRequest?.url), final: GameFiles.source(item.response?.url),
            redirects: item.redirects, method: download.originalRequest?.httpMethod ?? "—",
            mime: item.response?.mimeType ?? "—", bytes: Int64(bytes)))
        do {
            try store(folder)
            notice = "Сохранено · " + folder.name + " / " + url.lastPathComponent
            if folder.name == "Blur", download.originalRequest?.url?.scheme == "blob",
               let tab = item.owner, tab.isGameCloud, tab.documentID == item.document {
                let script = """
                document.getElementById('blur-zip-tool')?.dispatchEvent(
                  new CustomEvent('lens-file-ready', {detail:filename}));
                return true;
                """
                tab.web.callAsyncJavaScript(script, arguments: ["filename":item.name], in: nil, in: .page) { _ in }
            }
        } catch { notice = "Файл получен, но журнал не записан. Проверьте место на устройстве." }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = transfers.first(where: { $0.download === download }) else { return }
        transfers.removeAll { $0 === item }
        item.respond(nil)
        if item.owner?.pendingFile === item { item.owner?.pendingFile = nil }
        if let file = item.file { try? FileManager.default.removeItem(at: file) }
        notice = "Загрузка прервана · " + item.name + " · код " + String((error as NSError).code)
    }
}

extension BrowserTab {
    var isGameCloud: Bool {
        guard let page = web.url else { return false }
        return page.scheme?.lowercased() == "https" && page.host?.lowercased() == "gamecloud.uz" &&
            (page.port ?? 443) == 443 && page.user == nil && page.password == nil
    }

    func openBlur() {
        let library = GameLibrary.shared
        guard isGameCloud, let script = Self.tool("Blur") else {
            message = "Откройте https://gamecloud.uz и запустите Blur в этой вкладке."
            return
        }
        guard preferences.javaScript && preferences.downloads else {
            message = "Включите JavaScript и менеджер загрузок в настройках."
            return
        }
        if trackingGame && library.game(selectedGame)?.name != "Blur" {
            message = "Остановите запись другой игры перед выбором папки Blur."
            return
        }
        Task {
            do {
                let doc = documentID
                let shown = try await web.callAsyncJavaScript(script + "\nreturn !!document.querySelector('[data-lens-ui=blur]');",
                    arguments: [:], in: nil, contentWorld: .page)
                guard doc == documentID, isGameCloud, (shown as? Bool) == true else {
                    throw LensError("Откройте панель заново после загрузки страницы.")
                }
                let folder = library.games.first(where: { $0.name == "Blur" }) ?? Game(name: "Blur", page: web.url)
                try library.store(folder)
                selectedGame = folder.id
            } catch { message = error.localizedDescription }
        }
    }


    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        GameLibrary.shared.track(download, tab: self)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        GameLibrary.shared.track(download, tab: self)
    }

    func endRecording() {
        trackingGame = false
        captureTask?.cancel()
        captureTask = nil
        recordingID = UUID()
        acknowledgedFrames.removeAll()
    }

    func scheduleCapture() {
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.trackingGame == true else { return }
                await self?.collectResources()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func collectResources(begin: Bool = false) async {
        let library = GameLibrary.shared
        guard let selectedGame, library.game(selectedGame) != nil else { endRecording(); return }
        guard let page = web.url, Documents.webPage(page, allowHTTP: preferences.allowHTTP),
              let script = Self.tool("GameLog") else { return }
        let token = recordingID, doc = documentID
        do {
            let value = try await web.callAsyncJavaScript(script, arguments: [
                "session":token.uuidString, "documentKey":doc.uuidString, "begin":begin,
                "acknowledged": trackingGame ? acknowledgedFrames : [:]
            ], in: nil, contentWorld: world)
            guard !begin, !Task.isCancelled, token == recordingID, doc == documentID,
                  self.selectedGame == selectedGame, let text = value as? String, var game = library.game(selectedGame)
            else { return }
            let batch = try await Task.detached(priority:.utility) {
                try JSONDecoder().decode(GameBatch.self, from: Data(text.utf8))
            }.value
            guard !Task.isCancelled, token == recordingID, doc == documentID,
                  self.selectedGame == selectedGame, let latest = library.game(selectedGame) else { return }
            game = latest
            if batch.resources.isEmpty && !batch.limited { return }
            let count = game.resources.count, limited = game.limited
            GameFiles.merge(batch, into: &game)
            if count != game.resources.count || limited != game.limited { try library.store(game) }
            if trackingGame { acknowledgedFrames = batch.revisions ?? [:] }
        } catch {
            if !Task.isCancelled && doc == documentID { library.notice = "Сейчас журнал страницы недоступен." }
        }
    }
}

private enum GameArchive {
    // Build locally with bounded file reads and no second archive copy.
    static func make(_ game: Game) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let result = folder.appendingPathComponent(game.name + ".zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try StreamingZip.archiveDirectory(GameFiles.directory(game),to:result) }
        catch {
            try? FileManager.default.removeItem(at:folder)
            throw error
        }
        return result
    }
}

struct DownloadsPanel: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var library = GameLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var export: ShareFile?
    @State private var working = false
    @State private var deleting = false
    @State private var freeSpace: Int64?
    @State private var spaceWarning = false

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func availableSpace() -> Int64? {
        let home = URL(fileURLWithPath:NSHomeDirectory(), isDirectory:true)
        return try? home.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    private func buildArchive(_ game: Game) {
        working = true
        Task {
            defer { working = false; freeSpace = availableSpace() }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try GameArchive.make(game) }.value
                export = ShareFile(url: url)
            } catch { library.notice = "Не удалось создать ZIP. " + error.localizedDescription }
        }
    }

    private func singleFile(_ game: Game, _ file: GameFile) -> URL? {
        guard GameFiles.safeName(file.filename, fallback:"") == file.filename, !file.filename.isEmpty else { return nil }
        let url = GameFiles.directory(game).appendingPathComponent(file.filename)
        return FileManager.default.fileExists(atPath:url.path) ? url : nil
    }


    private var selected: Game? { library.game(tab.selectedGame) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { AssetsPanel(tab:tab) } label: { Label("Файлы игры · кэш и ZIP",systemImage:"folder.fill") }
                    NavigationLink { DatabasePanel(tab:tab) } label: {
                        Label("База игры",systemImage:"tray.full.fill")
                    }
                    LabeledContent("Сохранено в Lens", value:size(library.games.reduce(0) { $0 + $1.totalBytes }))
                    if let freeSpace { LabeledContent("Доступно для записи",value:size(freeSpace)) }
                    if let selected { LabeledContent("Эта папка",value:size(selected.totalBytes)) }
                } footer: {
                    Text("Сумма размеров полученных файлов, импортов и снимков базы. Место на устройстве оценивает iOS. Хранилище сайтов WebKit учитывается отдельно.")
                }
                Section {
                    TextField("Название игры", text: $name)
                    Button("Создать и выбрать папку") {
                        let folder = Game(name: name, page: tab.web.url)
                        do {
                            if let existing = library.games.first(where: { $0.name.caseInsensitiveCompare(folder.name) == .orderedSame }) {
                                tab.selectedGame = existing.id
                                library.notice = "Выбрана существующая папка · " + existing.name
                            } else {
                                try library.store(folder)
                                tab.selectedGame = folder.id
                            }
                            name = ""
                        } catch { library.notice = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tab.trackingGame)
                    if !library.games.isEmpty {
                        Picker("Папка", selection: $tab.selectedGame) {
                            Text("Выберите игру").tag(nil as UUID?)
                            ForEach(library.games) { game in
                                Text(game.name).tag(Optional(game.id))
                            }
                        }.disabled(tab.trackingGame)
                    }
                } header: { Text("Одна игра · одна папка") } footer: {
                    Text("Выберите игру перед запуском. Названия файлов, пути без параметров и журнал сохраняются на устройстве.")
                }
                if let info = library.notice {
                    Button { library.notice = nil } label: { Text(info).font(.footnote) }
                }
                if !library.transfers.isEmpty {
                    Section("Сейчас загружаются") {
                        ForEach(library.transfers) { item in
                            VStack(alignment: .leading) {
                                Text(item.name).font(.headline)
                                Text(library.game(item.gameID)?.name ?? "Выбор папки").font(.caption)
                                ProgressView(item.download.progress)
                                Button("Отменить", role: .destructive) { library.cancel(item) }
                            }
                        }
                    }
                }
                if let game = selected {
                    controls(game)
                    Section("Полученные файлы · \(game.files.count)") {
                        ForEach(game.files.reversed()) { file in
                            DisclosureGroup(file.filename) {
                                Text(file.method + " · " + file.mime + " · " + ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                Text("Страница · " + file.page)
                                Text("Запрос · " + file.original)
                                ForEach(file.redirects.indices, id: \.self) { i in Text("→ " + file.redirects[i]) }
                                Text("Ответ · " + file.final)
                                if let url = singleFile(game,file) {
                                    ShareLink(item:url) { Label("Сохранить или отправить файл",systemImage:"square.and.arrow.up") }
                                } else { Text("Файл не найден на устройстве.").foregroundStyle(.secondary) }
                            }.font(.footnote).textSelection(.enabled)
                        }
                        if game.files.isEmpty { Text("Файлов WebKit пока нет.").foregroundStyle(.secondary) }
                    }
                    Section("Запросы игры · \(game.resources.count)") {
                        if game.limited { Text("Достигнут предел записей. Журнал может быть неполным.").foregroundStyle(.orange) }
                        NavigationLink("Адреса, протоколы и размеры") { ResourceList(game: game) }
                    }
                    Button("Удалить папку", role: .destructive) { deleting = true }
                        .disabled(tab.trackingGame)
                        .confirmationDialog("Удалить папку «" + game.name + "», журнал и все файлы?", isPresented: $deleting, titleVisibility: .visible) {
                            Button("Удалить", role: .destructive) {
                                do { try library.remove(game); tab.selectedGame = nil }
                                catch { library.notice = error.localizedDescription }
                            }
                        }
                }
            }
            .disabled(working)
            .overlay { if working { ProgressView("Подготовка ZIP…").padding().background(.regularMaterial) } }
            .onAppear { freeSpace = availableSpace() }
            .onChange(of:library.transfers.count) { _ in freeSpace = availableSpace() }
            .navigationTitle("Загрузки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .sheet(item: $export) { SharePanel(item: $0) }
        }
    }

    private func controls(_ game: Game) -> some View {
        Section {
            if tab.trackingGame {
                Button("Остановить запись") {
                    Task { await tab.collectResources(); tab.endRecording() }
                }
            } else {
                Button("Начать запись игры") {
                    tab.endRecording()
                    tab.trackingGame = true
                    Task {
                        await tab.collectResources(begin: true)
                        if tab.trackingGame { tab.scheduleCapture(); dismiss() }
                    }
                }.disabled(tab.web.url == nil || !tab.preferences.downloads)
            }
            Button("Добавить доступные запросы страницы") {
                Task { await tab.collectResources() }
            }.disabled(tab.web.url == nil || !tab.preferences.downloads)
            Button {
                freeSpace = availableSpace()
                if let freeSpace, freeSpace < game.exportEstimate { spaceWarning = true }
                else { buildArchive(game) }
            } label: { Label("Сохранить папку в ZIP", systemImage: "doc.zipper") }
                .disabled(tab.trackingGame || library.transfers.contains { $0.gameID == game.id })
                .confirmationDialog("Для ZIP и возможной копии при передаче может потребоваться около " + size(game.exportEstimate) + ". Можно сохранить файлы по отдельности.",
                                    isPresented:$spaceWarning, titleVisibility:.visible) {
                    Button("Продолжить экспорт") { buildArchive(game) }
                    Button("Отмена",role:.cancel){}
                }
        } header: { Text(game.name) } footer: {
            Text("При записи файлы из этой вкладки сохраняются автоматически. Для ресурсов внутри сайта доступен журнал без содержимого. Остановите запись и дождитесь завершения загрузок перед экспортом.")
        }
    }
}

private struct ResourceList: View {
    let game: Game
    @State private var query = ""
    private var matches: [GameResource] {
        game.resources.filter {
            query.isEmpty || [$0.url, $0.source, $0.transport, $0.delivery].joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        List(matches) { item in
            VStack(alignment: .leading, spacing: 5) {
                Text(item.source + " · " + item.transport + " · " + String(item.duration) + " мс").foregroundStyle(Color.lens)
                Text(item.page).foregroundStyle(.secondary)
                Text("→ " + item.url).font(.caption.monospaced())
                if let bytes = item.transferred { Text("Передано · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                if let bytes = item.bytes { Text("Размер · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                if item.worker { Text("Service Worker") }
                if !item.delivery.isEmpty { Text(item.delivery) }
                if let status = item.status { Text("HTTP \(status)") }
            }.font(.footnote).textSelection(.enabled)
        }.searchable(text: $query, prompt: "Адрес, тип или протокол").navigationTitle(game.name)
    }
}
