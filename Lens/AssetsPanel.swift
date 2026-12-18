import SwiftUI
import UniformTypeIdentifiers
import WebKit

private func assetSize(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount:n,countStyle:.file)
}

@MainActor
struct AssetsPanel: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var library = GameLibrary.shared
    var close: (() -> Void)? = nil
    @State private var name = ""
    @State private var catalog = AssetCatalog()
    @State private var site: SiteAssets?
    @State private var groups: [AssetSource] = []
    @State private var source: AssetSource?
    @State private var status = ""
    @State private var progress = Progress(totalUnitCount:0)
    @State private var job: Task<Void,Never>?
    @State private var chooser: Kind = .files
    @State private var picking = false
    @State private var share: ShareFile?
    @State private var showExport = false
    @State private var showPage = false
    @State private var remove: AssetBatch?

    private enum Kind {
        case folder, files, zip
        var type: UTType {
            switch self { case .folder: return .folder; case .files: return .data; case .zip: return .zip }
        }
    }

    private var selected: Game? { library.game(tab.selectedGame) }
    private var canWrite: Bool { tab.persistent && tab.preferences.downloads }
    private var working: Bool { job != nil }
    private var defaultName: String { tab.web.url?.host ?? "Игра" }

    var body: some View {
        List {
            chooseGame
            if !status.isEmpty {
                Section { Text(status).font(.footnote).textSelection(.enabled) }
            }
            if let game = selected, !catalog.files.isEmpty { summary(game) }
            browser
            local
            if let game = selected, let batches = game.imports, !batches.isEmpty {
                history(batches)
            }
        }
        .navigationTitle("Файлы игры")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let close { ToolbarItem(placement:.confirmationAction) { Button("Готово",action:close).disabled(working) } }
        }
        .disabled(working)
        .interactiveDismissDisabled(working)
        .navigationBarBackButtonHidden(working)
        .overlay {
            if working {
                VStack(spacing:14) {
                    ProgressView()
                    TimelineView(.periodic(from:.now,by:0.35)) { _ in
                        Text("Обработка · " + assetSize(progress.completedUnitCount)).font(.subheadline.monospacedDigit())
                    }
                    Button("Отменить",role:.cancel) { job?.cancel() }.buttonStyle(.bordered)
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
            }
        }
        .task(id:tab.selectedGame) {
            await reload()
        }
        .onChange(of:tab.selectedGame) { _ in tab.stateChanged?() }
        .onChange(of:tab.location) { _ in if !working { clearList() } }
        .onDisappear { if !working { clearList() } }
        .fileImporter(isPresented:$picking,allowedContentTypes:[chooser.type],
                      allowsMultipleSelection:chooser != .folder) { result in
            do { let urls = try result.get(); if !urls.isEmpty { load(urls,unzip:chooser == .zip) } }
            catch { status = error.localizedDescription }
        }
        .sheet(item:$share) { SharePanel(item:$0) }
        .confirmationDialog("Скопировать локальные файлы?",isPresented:Binding(
            get:{source != nil},set:{if !$0 {source=nil}}),titleVisibility:.visible,presenting:source) { item in
                Button("Скопировать в папку игры") { copy(item) }
                Button("Отмена",role:.cancel){}
            } message: { item in
                Text(item.title + "\nТолько с разрешения владельца. Содержимое файлов может включать личные данные. Оставьте Lens открытым.")
            }
        .confirmationDialog("Подготовить один ZIP?",isPresented:$showExport,titleVisibility:.visible) {
            Button("Собрать и поделиться") { export() }
            Button("Отмена",role:.cancel){}
        } message: {
            Text("Нужно свободное место для ZIP и сохранённой копии. В архив попадут все импортированные файлы и отчёт проверки. Убедитесь, что их можно передавать.")
        }
        .confirmationDialog("Удалить импорт и его файлы?",isPresented:Binding(
            get:{remove != nil},set:{if !$0 {remove=nil}}),titleVisibility:.visible,presenting:remove) { batch in
                Button("Удалить из Lens",role:.destructive) { delete(batch) }
                Button("Отмена",role:.cancel){}
            } message: { _ in Text("Исходные загрузки и хранилище сайта сохранятся. Повторно пропущенные дубликаты хранятся только в первом импорте.") }
    }

    private var chooseGame: some View {
        Section {
            Picker("Папка игры",selection:$tab.selectedGame) {
                Text("Новая папка").tag(nil as UUID?)
                ForEach(library.games) { game in Text(game.name).tag(Optional(game.id)) }
            }.disabled(tab.trackingGame)
            if selected == nil { TextField(defaultName,text:$name).autocorrectionDisabled() }
            if !canWrite { Text("Для импорта нужна обычная вкладка и включённый менеджер загрузок.").foregroundStyle(.orange) }
        } footer: {
            if catalog.files.isEmpty {
                Text("Пока нет копий ресурсов. Выберите хранилище сайта, папку или готовые части ZIP. Записи в журнале сети содержат только сведения о запросах.")
            }
        }
    }

    private func summary(_ game: Game) -> some View {
        let check = catalog.check
        return Section {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(assetSize(catalog.bytes)).font(.title2.bold())
                    Text("Файлов на устройстве · \(catalog.files.count)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"folder.fill").font(.largeTitle).foregroundStyle(Color.lens)
            }
            if catalog.files.allSatisfy(\.isHTML) { Text("В папке только HTML. Данные игры не найдены.").foregroundStyle(.orange) }
            if check.manifests > 0 {
                ProgressView(value:Double(check.matched),total:Double(max(1,check.total))) {
                    Text("Совпали путь и размер · \(check.matched) из \(check.total)").font(.footnote)
                }
                if !check.missing.isEmpty || !check.wrongSize.isEmpty {
                    NavigationLink { AssetIssues(check:check) } label: {
                        Label("Нет файлов · \(check.missing.count)   Другой размер · \(check.wrongSize.count)",systemImage:"exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.orange)
                    }
                }
            } else {
                Text("Без install-manifest.json полнота неизвестна.").font(.footnote).foregroundStyle(.secondary)
            }
            if !check.unreadable.isEmpty { Text("Не удалось проверить манифестов · \(check.unreadable.count)").foregroundStyle(.orange) }
            NavigationLink { AssetBrowser(tab:tab,game:game,files:catalog.files) } label: {
                Label("Файлы и код",systemImage:"doc.text.magnifyingglass")
            }
            Button { showExport = true } label: {
                Label("Сохранить одним ZIP",systemImage:"square.and.arrow.up").font(.headline)
            }
        } header: { Text("На устройстве") } footer: {
            Text("Папка files и index.json. Только копии файлов, без сетевого журнала и исходных частей ZIP.")
        }
    }

    private var browser: some View {
        Section {
            Button { scan() } label: { Label("Найти хранилища сайта",systemImage:"externaldrive.badge.magnifyingglass") }
                .disabled(tab.web.url?.scheme != "https" || !canWrite)
            Button { showPage = true } label: { Label("Взять ресурсы страницы",systemImage:"doc.on.doc") }
                .disabled(tab.web.url?.scheme != "https" || !canWrite)
                .confirmationDialog("Сохранить ресурсы открытого документа?",isPresented:$showPage,titleVisibility:.visible) {
                    Button("Скопировать ресурсы") { pageFiles() }
                    Button("Отмена",role:.cancel){}
                } message: {
                    Text("WebKit передаст снимок в память. На тяжёлых страницах сначала используйте кэш. В папку попадут доступные файлы текущего сайта. Проверьте личные данные перед передачей.")
                }
            ForEach(groups) { item in
                Button { source = item } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.title).multilineTextAlignment(.leading)
                        Text(item.label + (item.count.map { " · путей \($0)" } ?? " · выбрать таблицу"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.disabled(!canWrite)
            }
        } header: { Text(tab.web.url?.host ?? "Сайт") } footer: {
            Text("После запуска игры выберите один кэш или таблицу. Читаются статические файлы этого HTTPS-сайта и двоичные записи с файловыми путями. Данные запрашиваются локально. Для следующего хранилища обновите список.")
        }
    }

    private var local: some View {
        Section {
            Button { pick(.folder) } label: { Label("Импорт папки",systemImage:"folder.badge.plus") }
            Button { pick(.files) } label: { Label("Файлы или копия базы",systemImage:"externaldrive") }
            Button { pick(.zip) } label: { Label("Объединить части ZIP",systemImage:"doc.zipper") }
            if let game = selected, !game.files.isEmpty {
                let archives = downloads(game,zip:true)
                let other = downloads(game,zip:false)
                if !archives.isEmpty { Button("Из загрузок Lens · ZIP (\(archives.count))") { load(archives,unzip:true) } }
                if !other.isEmpty { Button("Из загрузок Lens · файлы (\(other.count))") { load(other,unzip:false) } }
            }
        } header: { Text("Импорт с устройства") } footer: {
            Text("Выберите сразу все самостоятельные ZIP без сжатия, включая части Blur. Для других архивов сначала используйте «Распаковать» в «Файлах». Копии DB, WAL и SHM храните вместе. Lens не заменяет живую базу сайта.")
        }.disabled(!canWrite)
    }

    private func history(_ batches: [AssetBatch]) -> some View {
        Section("История импорта") {
            ForEach(batches.reversed()) { batch in
                VStack(alignment:.leading,spacing:5) {
                    Text(batch.origin + " · " + assetSize(batch.bytes)).font(.headline)
                    Text(batch.created.formatted(date:.abbreviated,time:.shortened))
                    Text("Добавлено \(batch.files) · Повторы \(batch.duplicates) · Пропущено \(batch.skipped)")
                }.font(.caption)
                .swipeActions { Button("Удалить",role:.destructive) { remove = batch } }
            }
        }
    }

    private func downloads(_ game: Game, zip: Bool) -> [URL] {
        game.files.compactMap { file in
            guard file.filename.lowercased().hasSuffix(".zip") == zip,
                  GameFiles.safeName(file.filename,fallback:"") == file.filename else { return nil }
            return GameFiles.directory(game).appendingPathComponent(file.filename)
        }
    }

    private func pick(_ kind: Kind) { chooser = kind; picking = true }

    private func clearList() {
        let old = site
        groups = []
        site = nil
        Task { await old?.close() }
    }

    private func folder() throws -> Game {
        guard canWrite else { throw LensError("Откройте обычную вкладку и включите загрузки.") }
        if let game = selected { return game }
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let game = Game(name:title.isEmpty ? defaultName : title,page:tab.web.url)
        guard !library.games.contains(where:{$0.name.caseInsensitiveCompare(game.name) == .orderedSame}) else {
            throw LensError("Выберите существующую папку игры или задайте новое имя.")
        }
        try library.store(game)
        tab.selectedGame = game.id
        return game
    }

    private func reload() async {
        catalog = AssetCatalog()
        guard let game = selected else { return }
        do {
            let value = try await Task.detached { try AssetCatalog.read(game) }.value
            if !Task.isCancelled, tab.selectedGame == game.id, selected?.imports?.count == game.imports?.count {
                catalog = value
            }
        } catch { status = error.localizedDescription }
    }

    private func run(_ action: @escaping @MainActor (Progress) async throws -> Void) {
        guard !working else { return }
        status = ""
        progress = Progress(totalUnitCount:0)
        job = Task {
            defer { job = nil }
            do { try await action(progress) }
            catch { status = Task.isCancelled ? "Операция отменена." : error.localizedDescription }
        }
    }

    private func scan() {
        run { _ in
            clearList()
            let reader = try SiteAssets(tab)
            let (items, warning) = try await reader.list()
            try Task.checkCancellation()
            groups = items
            site = reader
            status = (items.isEmpty ? "Не нашли доступных хранилищ. Запустите игру или импортируйте файлы. " : "") + warning
        }
    }

    private func commit(_ batch: AssetBatch, _ game: Game) async throws {
        do {
            try Task.checkCancellation()
            guard var live = library.game(game.id) else { throw LensError("Папка уже удалена.") }
            live.imports = (live.imports ?? []) + [batch]
            try library.store(live)
        } catch {
            try? FileManager.default.removeItem(at:AssetCatalog.directory(batch.id,game))
            throw error
        }
        status = "Сохранено \(batch.files) · \(assetSize(batch.bytes)). Повторы \(batch.duplicates), пропущено \(batch.skipped)."
        await reload()
    }

    private func copy(_ item: AssetSource) {
        guard let reader = site else { return }
        run { meter in
            defer { clearList() }
            let game = try folder()
            let batch = try await reader.save(item,game:game,progress:meter)
            try await commit(batch,game)
        }
    }

    private func load(_ urls: [URL], unzip: Bool) {
        run { meter in
            let game = try folder()
            let work = Task.detached(priority:.userInitiated) {
                let writer = try AssetWriter(game) { meter.completedUnitCount = $0 }
                return try writer.local(urls,unzip:unzip)
            }
            let batch = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{work.cancel()})
            try await commit(batch,game)
        }
    }

    private func pageFiles() {
        run { meter in
            guard let page = tab.web.url, Documents.webPage(page,allowHTTP:false) else { throw LensError("Нужна HTTPS-страница.") }
            let doc = tab.documentID
            let game = try folder()
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                tab.web.createWebArchiveData { result in continuation.resume(with:result) }
            }
            guard doc == tab.documentID, tab.web.url == page else { throw LensError("Страница изменилась.") }
            try Task.checkCancellation()
            let work = Task.detached(priority:.userInitiated) {
                let writer = try AssetWriter(game) { meter.completedUnitCount = $0 }
                return try writer.pageFiles(data,page:page)
            }
            let batch = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{work.cancel()})
            try await commit(batch,game)
        }
    }

    private func export() {
        guard let game = selected else { return }
        let bundle = catalog
        run { meter in
            let work = Task.detached(priority:.userInitiated) {
                try bundle.archive(game) { meter.completedUnitCount = $0 }
            }
            let url = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{work.cancel()})
            share = ShareFile(url:url)
        }
    }

    private func delete(_ batch: AssetBatch) {
        guard var game = selected, let previous = game.imports else { return }
        run { _ in
            game.imports = previous.filter{$0.id != batch.id}
            try library.store(game)
            let dir = AssetCatalog.directory(batch.id,game)
            do { try await Task.detached { try FileManager.default.removeItem(at:dir) }.value }
            catch {
                if var live = library.game(game.id) {
                    live.imports = previous
                    try library.store(live)
                }
                throw error
            }
            await reload()
        }
    }
}

private struct AssetIssues: View {
    let check: AssetCheck
    @State private var search = ""
    var body: some View {
        List {
            Section("Не хватает") { rows(check.missing) }
            Section("Размер не совпал") { rows(check.wrongSize) }
        }.navigationTitle("Проверка файлов").searchable(text:$search,prompt:"Путь")
    }
    private func rows(_ values: [String]) -> some View {
        let filtered = values.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        return ForEach(filtered.indices,id:\.self) { i in Text(filtered[i]).font(.caption.monospaced()).textSelection(.enabled) }
    }
}

private struct AssetBrowser: View {
    @ObservedObject var tab: BrowserTab
    let game: Game
    let files: [AssetRecord]
    @State private var query = ""
    @State private var large = false
    @State private var report: Inspection?
    @State private var error = ""
    @State private var reading = false
    private var rows: [AssetRecord] {
        let subset = files.filter { query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) }
        return large ? subset.sorted{$0.bytes > $1.bytes} : subset
    }
    var body: some View {
        List {
            Toggle("Сначала крупные",isOn:$large)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            ForEach(rows) { item in
                let url = item.file(in:game)
                HStack {
                    Button {
                        reading = true
                        Task {
                            defer { reading = false }
                            do { report = try await Task.detached { try GameDatabase.preview(url) }.value }
                            catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        VStack(alignment:.leading,spacing:5) {
                            Text(item.path).multilineTextAlignment(.leading)
                            Text(assetSize(item.bytes) + " · CRC32 " + item.crc32).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    ShareLink(item:url) { Image(systemName:"square.and.arrow.up") }
                }.buttonStyle(.borderless)
            }
        }.navigationTitle("Файлы и код").searchable(text:$query,prompt:"Имя, расширение или папка")
        .disabled(reading).overlay { if reading { ProgressView() } }
        .fullScreenCover(item:$report) { InspectorScreen(report:$0,tab:tab) }
    }
}
