import SwiftUI
import WebKit

struct DatabasePanel: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var library = GameLibrary.shared
    @State private var includeCache = true
    @State private var request = false
    @State private var working = false
    @State private var message: String?
    @State private var title = ""
    @State private var report: Inspection?
    @State private var remove: SavedGamePage?

    private var selected: Game? { library.game(tab.selectedGame) }
    private var name: String {
        let custom = title.trimmingCharacters(in:.whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return tab.isGameCloud ? "GameCloud" : (tab.web.url?.host ?? "Игра")
    }

    var body: some View {
        List {
            NavigationLink { AssetsPanel(tab:tab) } label: { Label("Файлы игры · кэш и ZIP",systemImage:"folder.fill") }
            Section {
                Picker("Папка игры",selection:$tab.selectedGame) {
                    Text("Новая папка").tag(nil as UUID?)
                    ForEach(library.games) { game in Text(game.name).tag(Optional(game.id)) }
                }.disabled(tab.trackingGame)
                if selected == nil { TextField(name,text:$title).autocorrectionDisabled() }
                if let page = tab.web.url {
                    Text(GameFiles.source(page)).font(.caption.monospaced()).lineLimit(3).foregroundStyle(.secondary)
                }
                Toggle("Код из Cache Storage",isOn:$includeCache)
                Button { request = true } label: {
                    Label("Сохранить снимок в базу",systemImage:"tray.and.arrow.down.fill")
                }.disabled(tab.web.url == nil || !tab.persistent || !tab.preferences.downloads)
                if !tab.persistent { Text("Для сохранения откройте обычную вкладку.").foregroundStyle(.orange) }
                if !tab.preferences.downloads { Text("Включите менеджер загрузок в настройках.").foregroundStyle(.orange) }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
            } header: {
                Label("База игры",systemImage:"externaldrive.fill")
            } footer: {
                Text("Сохраняются текущая страница, доступные фреймы, пути запросов, схема IndexedDB и выбранные тексты JS, CSS и HTML. Файлы сайта не меняются. Записи IndexedDB, пароли и cookies отдельно не запрашиваются.")
            }
            if let game = selected {
                let pages = game.snapshots ?? []
                Section {
                    ForEach(pages.reversed()) { page in
                        snapshot(page,in:game)
                    }
                    if pages.isEmpty { Text("Снимков пока нет. Сохраните один до запуска игры и второй после.").foregroundStyle(.secondary) }
                } header: { Text("Снимки · \(pages.count)") } footer: {
                    Text("Нажмите «Проверить код», чтобы открыть статический анализ и поиск. Для экспорта файлов вместе со структурой «Базы» выберите «Загрузки → Сохранить папку в ZIP».")
                }
                if !game.files.isEmpty {
                    Section("Файлы из загрузок") {
                        ForEach(game.files.reversed()) { file in
                            Button {
                                let url = GameFiles.directory(game).appendingPathComponent(file.filename)
                                guard GameFiles.safeName(file.filename,fallback:"") == file.filename else { return }
                                open { try GameDatabase.preview(url) }
                            } label: {
                                Label(file.filename,systemImage:"doc.text.magnifyingglass")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("База игры")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working)
        .overlay {
            if working { ProgressView("Работа с файлами…").padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) }
        }
        .fullScreenCover(item:$report) { item in InspectorScreen(report:item,tab:tab) }
        .confirmationDialog("Сохранить в «\(selected?.name ?? name) → База»?",isPresented:$request,titleVisibility:.visible) {
            Button("Сохранить на устройстве") { capture() }
            Button("Отмена",role:.cancel){}
        } message: {
            Text("Текст страницы и скрипты могут содержать личные данные. Ресурсы повторно не загружаются. В ZIP папки войдут все её снимки.")
        }
        .confirmationDialog("Удалить этот снимок из базы?",isPresented:Binding(
            get:{remove != nil},set:{if !$0 {remove=nil}}),titleVisibility:.visible,presenting:remove) { page in
                Button("Удалить снимок",role:.destructive) { delete(page) }
                Button("Отмена",role:.cancel){}
        } message:{ _ in Text("Данные сайта, файлы загрузок и другие снимки сохранятся.") }
    }

    private func snapshot(_ page: SavedGamePage, in game: Game) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(page.created.formatted(date:.abbreviated,time:.standard)).font(.subheadline.bold())
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount:page.bytes,countStyle:.file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(page.page).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
            Text("Запросы · \(page.requests)    Тексты · \(page.sources)    Базы · \(page.databases)")
                .font(.caption).foregroundStyle(Color.lens)
            HStack {
                Button("Проверить код") { open { try GameDatabase.reopen(page,game:game,section:"overview") } }
                Spacer()
                Menu {
                    Button("Сеть") { open { try GameDatabase.reopen(page,game:game,section:"network") } }
                    Button("Исходники") { open { try GameDatabase.reopen(page,game:game,section:"code") } }
                    Button("IndexedDB и кэш") { open { try GameDatabase.reopen(page,game:game,section:"store") } }
                    Button("Удалить снимок",role:.destructive) { remove = page }
                } label: { Label("Открыть",systemImage:"ellipsis.circle") }
            }.buttonStyle(.borderless)
        }.padding(.vertical,4)
    }

    private func open(_ action: @escaping @Sendable () throws -> Inspection) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do { report = try await Task.detached(priority:.userInitiated,operation:action).value }
            catch { message = error.localizedDescription }
        }
    }

    private func capture() {
        let doc = tab.documentID
        let folder = selected ?? Game(name:name,page:tab.web.url)
        let policy = includeCache
        guard tab.persistent, !working, tab.preferences.downloads else { return }
        if selected == nil, library.games.contains(where:{$0.name.caseInsensitiveCompare(folder.name) == .orderedSame}) {
            message = "Такая папка уже есть. Выберите её в списке или задайте новое имя."
            return
        }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let data = try await tab.snapshot("extended",currentID:doc,cacheChoice:policy)
                if library.game(folder.id) == nil {
                    guard tab.selectedGame == nil else { throw LensError("Изменилась папка игры.") }
                    try library.store(folder)
                    tab.selectedGame = folder.id
                    tab.stateChanged?()
                }
                let saved = try await Task.detached(priority:.userInitiated) {
                    try GameDatabase.save(data,game:folder)
                }.value
                do {
                    guard var game = library.game(folder.id) else { throw LensError("Папка игры удалена.") }
                    game.snapshots = (game.snapshots ?? []) + [saved]
                    try library.store(game)
                    message = "Снимок сохранён. Откройте его для проверки кода."
                } catch {
                    try? FileManager.default.removeItem(at:GameDatabase.folder(saved,game:folder))
                    throw error
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func delete(_ item: SavedGamePage) {
        guard var game = selected, game.snapshots?.contains(where:{$0.id == item.id}) == true else { return }
        let dir = GameDatabase.folder(item,game:game)
        let staged = dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".remove-"+item.id.uuidString)
        do {
            try FileManager.default.moveItem(at:dir,to:staged)
            game.snapshots?.removeAll(where:{$0.id == item.id})
            do { try library.store(game) }
            catch {
                try? FileManager.default.moveItem(at:staged,to:dir)
                throw error
            }
            try FileManager.default.removeItem(at:staged)
            message = "Снимок удалён."
        } catch { message = error.localizedDescription }
    }
}
