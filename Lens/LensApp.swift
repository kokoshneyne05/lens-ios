import SwiftUI
import WebKit
import UniformTypeIdentifiers

extension Color {
    static let lens = Color(red: 0.37, green: 0.94, blue: 0.76)
    static let coal = Color(red: 0.043, green: 0.059, blue: 0.078)
    static let panel = Color(red: 0.075, green: 0.098, blue: 0.129)
}

@main
struct LensApp: App {
    var body: some Scene {
        WindowGroup {
            Tabs().tint(Color.lens).preferredColorScheme(.dark)
        }
    }
}

private struct Tabs: View {
    @State private var tabs: [BrowserTab] = [BrowserTab()]
    @State private var active = 0
    @State private var listing = false

    var body: some View {
        let tab = tabs[min(active, tabs.count - 1)]
        BrowserScreen(tab: tab, count: tabs.count, showTabs: { listing = true })
            .id(tab.id)
            .sheet(isPresented: $listing) {
                NavigationStack {
                    List {
                        ForEach(tabs) { item in
                            Button {
                                active = tabs.firstIndex(where: { $0.id == item.id }) ?? 0
                                listing = false
                            } label: {
                                HStack {
                                    Image(systemName: item.id == tab.id ? "checkmark.circle.fill" : "globe")
                                    VStack(alignment: .leading) {
                                        Text(item.title).foregroundStyle(.white).lineLimit(1)
                                        Text(item.web.url?.host ?? "Lens").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }.swipeActions {
                                Button(role: .destructive) {
                                    let selected = tab.id
                                    item.cancel()
                                    item.web.stopLoading()
                                    tabs.removeAll { $0.id == item.id }
                                    if tabs.isEmpty { tabs = [BrowserTab()] }
                                    active = tabs.firstIndex(where: { $0.id == selected }) ?? 0
                                } label: { Label("Закрыть", systemImage: "trash") }
                            }
                        }
                    }
                    .navigationTitle("Вкладки")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Готово") { listing = false } }
                        ToolbarItem(placement: .primaryAction) {
                            Button { tabs.append(BrowserTab()); active = tabs.count - 1; listing = false }
                            label: { Label("Новая вкладка", systemImage: "plus") }
                            .disabled(tabs.count >= 8)
                        }
                    }
                }
            }
    }
}

private struct Radar: View {
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.lens.opacity(0.25), .clear], center: .center, startRadius: 2, endRadius: 82))
            ForEach(1...4, id: \.self) { i in
                Circle().stroke(Color.lens.opacity(0.18), lineWidth: 1)
                    .frame(width: CGFloat(i * 35), height: CGFloat(i * 35))
            }
            Circle().trim(from: 0.6, to: 0.92).stroke(Color.lens, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 105, height: 105)
            Image(systemName: "viewfinder").font(.system(size: 48, weight: .light))
            Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 18, weight: .bold))
            Circle().fill(Color.lens).frame(width: 7, height: 7).offset(x: 44, y: 29)
            Circle().fill(Color.lens).frame(width: 5, height: 5).offset(x: -57, y: -40)
        }.foregroundStyle(Color.lens).frame(width: 158, height: 158).accessibilityHidden(true)
    }
}

private struct BrowserScreen: View {
    @ObservedObject var tab: BrowserTab
    let count: Int
    let showTabs: () -> Void
    @State private var address = ""
    @FocusState private var focused: Bool
    @State private var importFiles = false
    @State private var options = false
    @State private var finding = false
    @State private var keyword = ""
    @State private var noMatch = false

    var body: some View {
        VStack(spacing: 0) {
            if tab.live {
                addressBar.padding(.horizontal, 12).padding(.vertical, 7)
                if tab.loading { ProgressView(value: tab.progress).progressViewStyle(.linear) }
                BrowserSurface(web: tab.web)
                if finding { findBar }
            } else {
                home
            }
            Divider()
            toolbar
        }
        .background(Color.coal)
        .onAppear { address = tab.location }
        .onChange(of: tab.location) { value in if !focused { address = value } }
        .overlay {
            if tab.busy {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Подготовка данных…")
                    Button("Отменить") { tab.cancel() }
                }.padding(28).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            }
        }
        .fullScreenCover(item: $tab.inspection) { InspectorScreen(report: $0) }
        .sheet(isPresented: $options) { Options(tab: tab) }
        .fileImporter(isPresented: $importFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            tab.loadReport {
                let urls = try result.get()
                return try await Task.detached(priority: .userInitiated) {
                    try Inspection(files: Documents.localFiles(urls))
                }.value
            }
        }
        .alert("Lens", isPresented: Binding(get: { tab.message != nil }, set: { if !$0 { tab.message = nil } })) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(tab.message ?? "") }
    }

    private var addressBar: some View {
        HStack(spacing: 10) {
            Image(systemName: tab.live && !focused ? "globe" : "magnifyingglass").foregroundStyle(.secondary)
            TextField("Адрес сайта или файла HTTPS", text: $address)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .focused($focused).submitLabel(.go)
                .onSubmit {
                    if tab.live { tab.open(address) } else { tab.fetch(address) }
                }
            if focused && !address.isEmpty {
                Button { address = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Очистить")
            } else if tab.live {
                Button {
                    if tab.loading { tab.web.stopLoading() } else { tab.web.reload() }
                } label: { Image(systemName: tab.loading ? "xmark" : "arrow.clockwise") }
                    .accessibilityLabel(tab.loading ? "Остановить" : "Обновить")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 46).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(focused ? Color.lens : Color.white.opacity(0.12)))
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Lens", systemImage: "viewfinder.circle.fill").font(.title2.bold()).foregroundStyle(Color.lens)
                    Spacer()
                    Label("Приватная вкладка", systemImage: "lock").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Веб-инспектор").font(.title.bold()).fixedSize(horizontal: false, vertical: true)
                        Text("Изучайте исходники и сетевые запросы прямо на iPhone.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Radar().scaleEffect(0.85).frame(width: 116)
                }
                VStack(spacing: 12) {
                    addressBar
                    Button { focused = false; tab.fetch(address) } label: {
                        Label("Получить код", systemImage: "chevron.left.forwardslash.chevron.right")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(Color.coal).background(Color.lens, in: RoundedRectangle(cornerRadius: 14))
                    }
                    Button { focused = false; tab.open(address) } label: {
                        Label("Открыть в браузере", systemImage: "globe")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(.white).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
                    }
                    Text("«Получить код» делает отдельный GET без запуска скриптов и без cookies. При открытии сайта в браузере JavaScript \(tab.javaScript ? "включён" : "выключен").")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Инструменты").font(.headline).padding(.top, 6)
                VStack(spacing: 0) {
                    row("Открыть файлы", "HTML, JS, CSS, HAR, JSON и TXT", "folder") { importFiles = true }
                    Divider().padding(.leading, 50)
                    row("Декодер", "Base64, Hex, URL, Gzip, Unicode", "curlybraces") { tool("decode") }
                    Divider().padding(.leading, 50)
                    row("Учебный пример", "Открыть демоотчёт без сети", "scope") { tool("overview", demo: true) }
                }.background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
            }.padding(.horizontal, 20).padding(.vertical, 14).frame(maxWidth: 600)
        }.scrollDismissesKeyboard(.interactively).frame(maxWidth: .infinity)
    }

    private func row(_ title: String, _ detail: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.white).font(.subheadline.bold())
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(15)
        }
    }

    private func tool(_ section: String, demo: Bool = false) {
        tab.inspection = Inspection(json: demo ? #"{"kind":"demo"}"# : #"{"kind":"files","files":[]}"#, section: section)
    }

    private var toolbar: some View {
        HStack {
            if tab.live {
                Button { tab.web.goBack() } label: { Image(systemName: "chevron.left").frame(width: 36,height: 44) }
                    .disabled(!tab.back).accessibilityLabel("Назад")
                Spacer()
                Button { tab.web.goForward() } label: { Image(systemName: "chevron.right").frame(width: 36,height: 44) }
                    .disabled(!tab.forward).accessibilityLabel("Вперёд")
                Spacer()
                Button { focused = false; tab.inspect() } label: {
                    Label("Снимок", systemImage: "viewfinder").font(.subheadline.bold()).padding(.horizontal, 12)
                        .frame(height: 38).background(Color.lens.opacity(0.12), in: Capsule())
                }
                Spacer()
            } else {
                Button { options = true } label: { Label("Настройки", systemImage: "slider.horizontal.3").font(.subheadline.bold()) }
                Spacer()
            }
            Button(action: showTabs) { Image(systemName: "\(count).square").frame(width: 42, height: 44) }
                .accessibilityLabel("Вкладки, \(count)")
            if tab.live {
                Spacer()
                Menu {
                    Button { tab.fetch(tab.location) } label: { Label("Получить исходник", systemImage: "doc.text") }
                    Button { finding.toggle() } label: { Label("Найти на странице", systemImage: "magnifyingglass") }
                    Button { options = true } label: { Label("Настройки вкладки", systemImage: "slider.horizontal.3") }
                    Button { importFiles = true } label: { Label("Открыть файлы", systemImage: "folder") }
                    Button { tool("decode") } label: { Label("Декодер", systemImage: "curlybraces") }
                    Button { tab.live = false; finding = false; tab.web.stopLoading() } label: { Label("Начальная страница", systemImage: "house") }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 38, height: 44) }
                .accessibilityLabel("Меню")
            } else if !tab.location.isEmpty {
                Button { tab.live = true; address = tab.location } label: { Image(systemName: "globe").frame(width: 44,height: 44) }
                    .accessibilityLabel("Вернуться на сайт")
            }
        }.font(.title3).padding(.horizontal, 16).frame(height: 56)
    }

    private var findBar: some View {
        HStack {
            TextField("Найти", text: $keyword).onSubmit { find(false) }.onChange(of: keyword) { _ in noMatch = false }
            if noMatch { Text("Нет").font(.caption) }
            Button { find(true) } label: { Image(systemName: "chevron.up") }
            Button { find(false) } label: { Image(systemName: "chevron.down") }
            Button("Готово") { finding = false; tab.web.find("", configuration: WKFindConfiguration()) { _ in } }
        }.padding(12)
    }

    private func find(_ backwards: Bool) {
        guard !keyword.isEmpty else { return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        tab.web.find(keyword, configuration: config) { result in noMatch = !result.matchFound }
    }
}

private struct Options: View {
    @ObservedObject var tab: BrowserTab
    @Environment(\.dismiss) var dismiss
    @State private var inspectable = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("JavaScript сайта", isOn: $tab.javaScript).onChange(of: tab.javaScript) { _ in
                        if tab.live { tab.web.reload() }
                    }
                    Toggle("Блокировать сторонние скрипты",
                           isOn: Binding(get: { tab.blockThirdParty }, set: { tab.setBlocking($0) }))
                        .disabled(tab.configuring)
                } footer: { Text("Изменения перезагружают открытую страницу. Каждая вкладка использует своё временное хранилище WebKit.") }
                Section {
                    Toggle("Читать код из Cache Storage", isOn: $tab.includeCache)
                    Toggle("Web Inspector через Mac", isOn: $inspectable)
                        .onChange(of: inspectable) { value in tab.web.isInspectable = value }
                        .onAppear { inspectable = tab.web.isInspectable }
                } footer: {
                    Text("При съёмке можно включить до 15 текстовых JS, CSS и HTML из кэшей текущего сайта. Записи IndexedDB не читаются. Для удалённой отладки нужен доверенный Mac с Safari.")
                }
                #if compiler(>=6.1)
                if #available(iOS 18.4, *) {
                    LocalAddonPanel(tab: tab)
                    Section {
                        if let url = tab.web.url, let host = url.host, tab.live {
                            Toggle("Lens Outline · " + (tab.outlineSite ?? host),
                                   isOn: Binding(get: { tab.outlineSite != nil }, set: { enabled in
                                Task { await tab.setOutline(enabled, for: url) }
                            })).disabled(tab.outlineBusy)
                        } else {
                            Text("Откройте сайт и выберите «Настройки вкладки», чтобы включить Lens Outline.")
                        }
                    } header: { Text("Веб-расширение") }
                    footer: {
                        Text("Включая подсветку, вы разрешаете встроенному расширению применять CSS на указанном хосте в этой приватной вкладке. Фреймы выделены оранжевым, формы бирюзовым, поля пароля фиолетовым. Страница перезагрузится.")
                    }
                }
                #endif
                Section("Работа с подозрительным кодом") {
                    Text("Сначала получите исходник. Открытие в браузере связывается с сайтом и может выполнить его код. Не вводите личные данные. Проверяйте разрешённые вам ресурсы. Снимки и выгрузки могут содержать конфиденциальную информацию.").font(.footnote)
                }
            }
            .navigationTitle("Вкладка").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}

#if compiler(>=6.1)
@available(iOS 18.4, *)
private struct LocalAddonPanel: View {
    @ObservedObject var tab: BrowserTab
    @State private var choosing = false
    @State private var folder = false
    @State private var selectionSite: URL?
    @State private var review: Addon?

    private func pick(folder: Bool) {
        self.folder = folder
        selectionSite = tab.web.url
        choosing = true
    }

    var body: some View {
        Section {
            if let label = tab.addonLabel {
                Text(label)
                Button("Отключить и перезагрузить", role: .destructive) {
                    Task { await tab.setAddon(nil) }
                }
            } else if tab.live, tab.web.url?.scheme == "https" {
                Button("Выбрать файл .user.js") { pick(folder: false) }
                Button("Выбрать папку Manifest V3") { pick(folder: true) }
            } else {
                Text("Откройте сайт, затем меню → Настройки вкладки.")
            }
            if tab.outlineBusy { ProgressView() }
            if let error = tab.outlineError { Text(error).font(.footnote).foregroundStyle(.orange) }
        } header: {
            Text("Локальное расширение")
        } footer: {
            Text("Один доверенный пакет на вкладку. Для проверки неизвестного файла без запуска выберите «Открыть файлы» на главной странице.")
        }
        .disabled(tab.outlineBusy)
        .fileImporter(isPresented: $choosing, allowedContentTypes: folder ? [.folder] : [.data]) { result in
            Task { @MainActor in
                do {
                    let url = try result.get()
                    guard let site = selectionSite, site == tab.web.url else {
                        throw LensError("Открытая страница изменилась.")
                    }
                    tab.outlineError = nil
                    review = try Addon.prepare(url, site: site)
                } catch { tab.outlineError = error.localizedDescription }
            }
        }
        .alert("Разрешить доступ к " + (review?.site.host ?? "сайту") + "?",
               isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
               presenting: review) { package in
            Button("Доверяю, включить") { Task { await tab.setAddon(package) } }
            Button("Отмена", role: .cancel) {}
        } message: { package in
            Text("\(package.label) · \(package.runsCode ? "JavaScript" : "CSS")\n\(package.paths.count) правил адресов. Расширение сможет менять страницу в этой приватной вкладке. Скрипты могут читать и отправлять её содержимое. После подтверждения страница перезагрузится. Отключение не отменяет совершённые действия.")
        }
    }
}
#endif
