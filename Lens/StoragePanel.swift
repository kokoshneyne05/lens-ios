import SwiftUI
import WebKit

private struct SiteMetrics: Decodable {
    let usage: Int64?
    let quota: Int64?
    let persistent: Bool?
    let granted: Bool?
}

private enum EraseRequest {
    case httpCache, all, site(WKWebsiteDataRecord)
    var question: String {
        switch self {
        case .httpCache: return "Очистить только сетевой кэш обычных вкладок и PWA?"
        case .all: return "Очистить общее хранилище Lens? Входы и локальные данные всех сайтов могут быть потеряны."
        case .site(let record): return "Удалить cookies, кэш и данные \(record.displayName), включая связанные поддомены?"
        }
    }
}

struct StoragePanel: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var library = GameLibrary.shared
    @State private var records: [WKWebsiteDataRecord] = []
    @State private var metrics: SiteMetrics?
    @State private var reading = false
    @State private var erasing = false
    @State private var request: EraseRequest?
    @State private var message: String?
    @State private var query = ""
    @State private var storeRequest = UUID()
    private let store = WKWebsiteDataStore.default()

    private func bytes(_ n: Int64?) -> String {
        guard let n else { return "Не сообщается" }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private func typeNames(_ record: WKWebsiteDataRecord) -> String {
        let types = record.dataTypes
        let pairs = [(WKWebsiteDataTypeCookies, "Cookies"), (WKWebsiteDataTypeLocalStorage, "Local Storage"),
                     (WKWebsiteDataTypeIndexedDBDatabases, "IndexedDB"), (WKWebsiteDataTypeDiskCache, "HTTP-кэш"),
                     (WKWebsiteDataTypeFetchCache, "Cache Storage"), (WKWebsiteDataTypeServiceWorkerRegistrations, "Service Worker")]
        let names = pairs.filter { types.contains($0.0) }.map { $0.1 }
        return names.isEmpty ? "Данные WebKit" : names.joined(separator: " · ")
    }

    private func refreshRecords() {
        let token = UUID()
        storeRequest = token
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { result in
            guard storeRequest == token else { return }
            records = result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }
    }

    private func refreshSite(requestPersistence: Bool = false) async {
        guard let page = tab.web.url, let script = BrowserTab.tool("Storage") else { return }
        let doc = tab.documentID
        reading = true
        defer { reading = false }
        do {
            let response = try await tab.web.callAsyncJavaScript(script, arguments: ["requestPersistence":requestPersistence],
                                                                in: nil, contentWorld: tab.world)
            guard !Task.isCancelled, tab.documentID == doc, tab.web.url == page,
                  let json = response as? String else { return }
            let stats = try JSONDecoder().decode(SiteMetrics.self, from: Data(json.utf8))
            metrics = stats
            if requestPersistence {
                switch stats.granted {
                case true?: message = "WebKit подтвердил защиту хранилища от автоматического вытеснения."
                case false?: message = "WebKit отказал. Данные по-прежнему сохраняются по обычным правилам."
                case nil: message = "Запрос недоступен для этой страницы или версии WebKit."
                }
            }
        } catch { metrics = nil }
    }

    private func erase(_ item: EraseRequest) {
        erasing = true
        let done: () -> Void = {
            erasing = false
            message = "Очистка завершена. Открытые страницы могут снова записать данные."
            refreshRecords()
            Task { await refreshSite() }
        }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        switch item {
        case .httpCache:
            store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache],
                             modifiedSince: .distantPast, completionHandler: done)
        case .all:
            store.removeData(ofTypes: types, modifiedSince: .distantPast, completionHandler: done)
        case .site(let site):
            store.removeData(ofTypes: types, for: [site], completionHandler: done)
        }
    }

    @ViewBuilder private var currentSite: some View {
        if let page = tab.web.url {
            Section {
                Label(tab.storageLabel, systemImage: tab.persistent ? "internaldrive" : "eye.slash")
                if reading { ProgressView() }
                if let usage = metrics?.usage, let quota = metrics?.quota, quota > 0 {
                    ProgressView(value: min(Double(usage)/Double(quota), 1))
                }
                LabeledContent("Занято сайтом", value: bytes(metrics?.usage))
                LabeledContent("Квота WebKit", value: bytes(metrics?.quota))
                if let pinned = metrics?.persistent {
                    LabeledContent("Защита от вытеснения", value: pinned ? "Да" : "Нет")
                    if !pinned && tab.persistent && page.scheme == "https" {
                        Button("Запросить защиту данных сайта") {
                            Task { await refreshSite(requestPersistence: true) }
                        }.disabled(reading)
                    }
                }
                Button("Обновить показания") {
                    refreshRecords()
                    Task { await refreshSite() }
                }.disabled(reading)
            } header: { Text(page.host ?? "Текущий сайт") } footer: {
                Text("Оценка WebKit для этого источника. Квота может меняться. Она не включает загрузки Lens. Защита от вытеснения зависит от WebKit и не продлевает срок действия входа.")
            }
        }
    }

    private var sites: some View {
        Section {
            TextField("Найти сайт", text:$query).textInputAutocapitalization(.never).autocorrectionDisabled()
            let visible = records.filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }
            ForEach(visible.indices, id:\.self) { i in
                let record = visible[i]
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(record.displayName).font(.subheadline.bold())
                        Text(typeNames(record)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role:.destructive) { request = .site(record) } label: {
                        Image(systemName:"trash").frame(width:36,height:38)
                    }.buttonStyle(.borderless).accessibilityLabel("Удалить данные " + record.displayName)
                }
            }
            if visible.isEmpty { Text("Нет записей").foregroundStyle(.secondary) }
        } header: { Text("Общее хранилище · \(records.count)") } footer: {
            Text("WebKit группирует записи по домену. Здесь видны сохранённые сайты из обычных вкладок и PWA. Приватные вкладки не входят в список.")
        }
    }

    var body: some View {
        List {
            currentSite
            Section {
                let files = library.games.flatMap { $0.files }
                LabeledContent("Загрузки Lens", value: bytes(files.reduce(Int64(0)) { $0 + $1.bytes }))
                LabeledContent("Получено файлов", value: String(files.count))
            } footer: { Text("По журналу загрузок. Управляйте файлами отдельно в разделе «Загрузки».") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            sites
            Section {
                Button("Очистить сетевой кэш", role: .destructive) { request = .httpCache }
                Button("Удалить данные всех сайтов", role: .destructive) { request = .all }
            } footer: { Text("Очистка сетевого кэша оставляет cookies, IndexedDB и Cache Storage. Удаление всех данных затронет обычные вкладки и PWA. Закладки и загрузки останутся.") }
        }
        .navigationTitle("Хранилище")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(erasing)
        .overlay { if erasing { ProgressView().padding().background(.regularMaterial) } }
        .task(id: tab.location) { metrics = nil; refreshRecords(); await refreshSite() }
        .confirmationDialog(request?.question ?? "Удаление", isPresented: Binding(
            get: { request != nil }, set: { if !$0 { request = nil } }),
            titleVisibility:.visible, presenting:request) { action in
            Button("Подтвердить удаление",role:.destructive){ erase(action) }
            Button("Отмена",role:.cancel){}
        }
    }
}


private struct HealthSnapshot: Decodable {
    let ready: String
    let resources, httpErrors, failures, canvases, frames: Int
    let wasm, webgl2, isolated, secure, journal: Bool
    let lastSeconds: Int?
}

struct RecoveryPanel: View {
    @ObservedObject var tab: BrowserTab
    @Environment(\.dismiss) private var dismiss
    @State private var data: HealthSnapshot?
    @State private var loading = false
    @State private var failure: String?
    @State private var pending: PWARendering?
    @State private var token = UUID()

    private func inspect() {
        let request = UUID()
        token = request
        let doc = tab.documentID
        guard let source = BrowserTab.tool("Health"), !tab.stopped else {
            failure = "Процесс страницы остановлен. Можно перезагрузить вкладку."
            return
        }
        loading = true
        failure = nil
        tab.web.callAsyncJavaScript(source, arguments:[:], in:nil, in:tab.world) { result in
            guard request == token else { return }
            loading = false
            guard doc == tab.documentID, case .success(let value) = result, let text = value as? String,
                  let info = try? JSONDecoder().decode(HealthSnapshot.self, from:Data(text.utf8)) else {
                failure = "Не удалось получить состояние страницы. Попробуйте обновить показания."
                return
            }
            data = info
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if token == request && loading {
                token = UUID()
                loading = false
                failure = "Страница не ответила за 4 секунды. Основной поток страницы может быть занят."
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Хранилище", value:tab.storageLabel)
                    if let start = tab.previewURL {
                        LabeledContent("Режим", value:tab.rendering.title)
                        LabeledContent("Запуск",value:start.host ?? "—")
                    }
                    if !tab.javaScript { Text("JavaScript сайта выключен. Для многих игр его нужно включить в настройках.").foregroundStyle(.orange) }
                    if tab.preferences.blockThirdParty { Text("Включена блокировка сторонних скриптов. Проверьте раздел «Сеть».").foregroundStyle(.orange) }
                    if let failure { Text(failure).foregroundStyle(.orange) }
                    if let data { rows(data) }
                    if loading { ProgressView() }
                    Button("Обновить показания"){ inspect() }.disabled(loading)
                } header: { Text(tab.displayHost) } footer: {
                    Text("Данные главного документа. Готовность HTML не означает, что игра запустилась. Статусы могут быть скрыты. Наличие API не гарантирует работу графики или загрузку игры.")
                }
                Section {
                    if tab.previewURL != nil {
                        ForEach(PWARendering.allCases,id:\.self) { mode in
                            Button { pending = mode } label: {
                                VStack(alignment:.leading,spacing:4){
                                    Text(mode.title).font(.headline)
                                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else { Button("Перезагрузить страницу") { pending = .standard } }
                    Button("Открыть сеть и журнал") {
                        dismiss()
                        tab.inspect("network")
                    }
                } header: { Text("Повторить запуск в этой вкладке") } footer: {
                    Text("Будет перезагружен текущий адрес. Хранилище останется тем же. Настройки блокировки, разрешения и импортированные WebExtension не меняются. Запись загрузок при повторном запуске остановится.")
                }
            }
            .navigationTitle("Диагностика запуска").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction){ Button("Готово") { dismiss() } } }
            .onAppear { inspect() }
            .onDisappear { token = UUID() }
            .confirmationDialog("Перезагрузить эту страницу? Несохранённый прогресс можно потерять.",
                isPresented:Binding(get:{pending != nil},set:{if !$0 { pending=nil }}),
                titleVisibility:.visible, presenting:pending) { mode in
                    Button("Перезагрузить") { dismiss(); tab.retry(mode) }
                    Button("Отмена", role:.cancel){}
            }
        }
    }

    @ViewBuilder private func rows(_ d: HealthSnapshot) -> some View {
        LabeledContent("Документ",value:d.ready)
        LabeledContent("Завершённых запросов",value:String(d.resources))
        if let age = d.lastSeconds { LabeledContent("Последний ответ",value:"\(age) с назад") }
        LabeledContent("HTTP 400 и выше",value:String(d.httpErrors))
        if d.journal { LabeledContent("Ошибки JS, CSP и ресурсов",value:String(d.failures)) }
        LabeledContent("Canvas / iframe",value:"\(d.canvases) / \(d.frames)")
        LabeledContent("WebAssembly", value:d.wasm ? "Есть" : "Нет")
        LabeledContent("WebGL 2 API",value:d.webgl2 ? "Есть" : "Нет")
        LabeledContent("Безопасный контекст",value:d.secure ? "Да" : "Нет")
        LabeledContent("crossOriginIsolated",value:d.isolated ? "Да" : "Нет")
    }
}

