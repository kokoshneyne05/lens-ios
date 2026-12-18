import SwiftUI
import WebKit

@MainActor
final class BrowserWorkspace: ObservableObject {
    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var active = 0
    @Published private(set) var closed: [TabBookmark] = []
    @Published var warning: String?
    private var parents: [UUID:UUID] = [:]
    private var lastSaved: LensSession?
    private var canWrite = true
    private var saveTask: Task<Void, Never>?

    var current: BrowserTab { tabs[min(active, tabs.count - 1)] }
    var canAdd: Bool { tabs.count < current.preferences.tabLimit }

    init() {
        let p = BrowserPreferences.read()
        do {
            let session = try LensSession.read(settings: p)
            closed = session.closed
            for record in session.tabs {
                let item = BrowserTab(preview: record.appStart.flatMap { URL(string: $0) }, restoring: record)
                if let parent = record.parent { parents[item.id] = parent }
                tabs.append(item)
            }
            active = tabs.firstIndex(where: { $0.id == session.active }) ?? 0
        } catch {
            // Never replace a file that could not be opened (e.g. unavailable protected data).
            canWrite = false
            warning = "Не удалось открыть сохранённые вкладки. Перезапустите Lens после разблокировки iPhone. Предыдущий файл оставлен на месте."
        }
        if tabs.isEmpty || p.privateByDefault {
            tabs.append(BrowserTab(privateTab: p.privateByDefault))
            active = tabs.count - 1
        }
        for item in tabs { observe(item) }
    }

    private func observe(_ tab: BrowserTab) {
        tab.stateChanged = { [weak self] in self?.scheduleSave() }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        guard canWrite, !tabs.isEmpty else { return }
        let p = BrowserPreferences.read()
        let snapshots = tabs.compactMap { $0.bookmark(parent: parents[$0.id]) }
        let state = LensSession(tabs: snapshots, active: current.id, closed: closed).allowed(p)
        if closed != state.closed { closed = state.closed }
        guard state != lastSaved else { return }
        do {
            try state.write(settings: p)
            lastSaved = state
        } catch {
            warning = "Не удалось записать список вкладок. Проверьте свободное место и доступность файлов."
        }
    }

    func select(_ tab: BrowserTab, load: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        active = index
        tab.resume()
        if load { tab.continuePage() }
        save()
    }

    func close(_ item: BrowserTab) {
        let target = current.id == item.id ? parents[item.id] : current.id
        if let snapshot = item.bookmark(parent: parents[item.id]) {
            var session = LensSession(closed: closed)
            session.rememberClosed(snapshot, limit: BrowserPreferences.read().recentLimit)
            closed = session.closed
        }
        item.stateChanged = nil
        item.endRecording()
        item.closeLogin()
        if let file = item.pendingFile { GameLibrary.shared.cancel(file) }
        item.cancel()
        item.web.stopLoading()
        tabs.removeAll { $0.id == item.id }
        parents[item.id] = nil
        if tabs.isEmpty {
            let fresh = BrowserTab(privateTab: BrowserPreferences.read().privateByDefault)
            observe(fresh)
            tabs = [fresh]
        }
        active = tabs.firstIndex(where: { $0.id == target }) ?? min(active, tabs.count - 1)
        current.resume()
        save()
    }

    @discardableResult
    func add(_ url: URL? = nil, privateMode: Bool? = nil) -> Bool {
        guard canAdd else {
            warning = "Достигнут максимум открытых вкладок. Закройте вкладку или измените предел в настройках."
            return false
        }
        let tab = current
        let inherit = url.flatMap { target in
            tab.web.url.map { tab.live && Documents.sameOrigin($0, target) }
        } ?? false
        let hidden = privateMode ?? (url == nil ? tab.preferences.privateByDefault : !tab.persistent)
        let next = BrowserTab(preview: url, parentStore: inherit ? tab.web.configuration.websiteDataStore : nil,
                              privateTab: hidden)
        observe(next)
        parents[next.id] = tab.id
        tabs.append(next)
        active = tabs.count - 1
        if let url { next.open(url.absoluteString) }
        save()
        return true
    }

    func reopen(_ mark: TabBookmark) -> Bool {
        let replaceBlank = current.persistent && !current.live && current.location.isEmpty &&
                           current.web.url == nil && current.pendingRestore == nil
        guard canAdd || replaceBlank, closed.contains(mark) else { return false }
        let p = BrowserPreferences.read()
        guard mark.permitted(p), !mark.isPWA || p.javaScript else {
            warning = "Проверьте ограничения протоколов, переходов PWA или JavaScript."
            return false
        }
        let item = BrowserTab(preview: mark.appStart.flatMap { URL(string: $0) }, restoring: mark, newIdentity: true)
        observe(item)
        if replaceBlank {
            current.stateChanged = nil
            parents[current.id] = nil
            tabs[active] = item
        } else {
            parents[item.id] = current.id
            tabs.append(item)
            active = tabs.count - 1
        }
        closed.removeAll { $0.id == mark.id }
        item.continuePage()
        save()
        return true
    }

    func clearRecent() { closed.removeAll(); save() }

    func forget(_ mark: TabBookmark) {
        closed.removeAll { $0.id == mark.id }
        save()
    }
}

struct WorkspaceTabs: View {
    @ObservedObject var model: BrowserWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var segment = 0
    @State private var query = ""
    @State private var confirmClear = false
    private let layout = [GridItem(.adaptive(minimum: 146, maximum: 260), spacing: 12)]

    private func newTab(_ hidden: Bool) {
        if model.add(privateMode: hidden) { dismiss() }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Список", selection: $segment) {
                    Text("Открыты · \(model.tabs.count)").tag(0)
                    Text("Закрыты · \(model.closed.count)").tag(1)
                }.pickerStyle(.segmented).padding(.horizontal)
                if segment == 0 { openList } else { recentList }
            }
            .background(Color.coal)
            .navigationTitle("Вкладки")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Название или адрес")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Готово") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { newTab(false) } label: { Label("Обычная вкладка", systemImage: "plus") }
                        Button { newTab(true) } label: { Label("Приватная вкладка", systemImage: "eye.slash") }
                    } label: { Image(systemName: "plus.circle.fill").font(.title2) }.disabled(!model.canAdd)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if segment == 0 {
                    HStack {
                        Button { newTab(false) } label: {
                            Label("Обычная",systemImage:"plus").frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent).foregroundStyle(Color.coal)
                        Button { newTab(true) } label: {
                            Label("Приватная",systemImage:"eye.slash").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered)
                    }.disabled(!model.canAdd).controlSize(.large).padding().background(.bar)
                }
            }
        }
    }

    private var openList: some View {
        let visible = model.tabs.filter {
            query.isEmpty || ($0.title + " " + $0.location).localizedCaseInsensitiveContains(query)
        }
        return ScrollView {
            if visible.isEmpty { Text("Вкладок не найдено").foregroundStyle(.secondary).padding() }
            LazyVGrid(columns: layout, spacing: 12) {
                ForEach(visible) { tab in
                    TabTile(tab: tab, active: model.current.id == tab.id, choose: {
                        model.select(tab)
                        dismiss()
                    }, close: { model.close(tab) })
                }
            }.padding(.horizontal)
            if !model.canAdd {
                Text("Достигнут предел вкладок. Измените его в настройках.").font(.footnote).foregroundStyle(.secondary).padding()
            }
        }
    }

    private var recentList: some View {
        List {
            if model.closed.isEmpty {
                Text("Здесь появятся закрытые обычные вкладки и PWA. Приватные страницы в список не попадают.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.closed.filter { query.isEmpty || $0.address.localizedCaseInsensitiveContains(query) }) { mark in
                Button {
                    if model.reopen(mark) { dismiss() }
                } label: {
                    HStack {
                        Image(systemName: mark.isPWA ? "app.badge" : "globe")
                        VStack(alignment: .leading) {
                            Text(mark.host).font(.headline).foregroundStyle(.primary)
                            Text(mark.address).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.uturn.backward")
                    }
                }
                .swipeActions { Button("Убрать",role:.destructive) { model.forget(mark) } }
            }
            if !model.closed.isEmpty {
                Button("Очистить список",role:.destructive){ confirmClear = true }
                    .confirmationDialog("Удалить только список закрытых вкладок?", isPresented:$confirmClear,
                                        titleVisibility:.visible) {
                        Button("Очистить список",role:.destructive){ model.clearRecent() }
                    }
            }
        }
    }
}

private struct TabTile: View {
    @ObservedObject var tab: BrowserTab
    let active: Bool
    let choose: () -> Void
    let close: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: !tab.persistent ? "eye.slash.fill" : (tab.previewURL == nil ? "globe" : "app.badge"))
                    .font(.title2).foregroundStyle(tab.persistent ? Color.lens : Color.purple).frame(height: 32)
                Text(tab.title).font(.subheadline.bold()).lineLimit(2).frame(minHeight: 40, alignment: .topLeading)
                Text(tab.displayHost).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                Text((tab.previewURL == nil ? "" : "PWA · ") + tab.storageLabel)
                    .font(.caption2.weight(.semibold)).foregroundStyle(tab.persistent ? Color.lens : Color.purple)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(active ? Color.lens : Color.clear, lineWidth: 2))
        }.buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button(action:close) {
                Image(systemName:"xmark.circle.fill").font(.title3).foregroundStyle(.secondary).frame(width:44,height:44)
            }.accessibilityLabel("Закрыть " + tab.title)
        }
    }
}

