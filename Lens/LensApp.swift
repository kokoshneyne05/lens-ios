import SwiftUI
import WebKit
import UniformTypeIdentifiers

extension Color {
    static let lens = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ?
        UIColor(red:0.37,green:0.94,blue:0.76,alpha:1) : UIColor(red:0.0,green:0.43,blue:0.34,alpha:1)
    })
    static let coal = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ?
        UIColor(red:0.043,green:0.059,blue:0.078,alpha:1) : UIColor(red:0.94,green:0.96,blue:0.97,alpha:1)
    })
    static let panel = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ?
        UIColor(red:0.082,green:0.11,blue:0.145,alpha:1) : UIColor.white
    })
}

@main
struct LensApp: App {
    var body: some Scene {
        WindowGroup {
            Tabs().tint(Color.lens)
        }
    }
}

private struct Tabs: View {
    @StateObject private var model = BrowserWorkspace()
    @Environment(\.scenePhase) private var phase
    @State private var listing = false
    @State private var started = false

    var body: some View {
        let tab = model.current
        BrowserScreen(tab: tab, count: model.tabs.count, showTabs: { listing = true },
                      launch: { _ = model.add($0) }, exitPreview: { model.close(tab) })
            .id(tab.id)
            .sheet(isPresented: $listing) {
                WorkspaceTabs(model: model)
            }
            .environmentObject(model)
            .onAppear {
                if !started {
                    started = true
                    if tab.preferences.loadActive { tab.continuePage() }
                }
            }
            .onChange(of: phase) { value in
                if value != .active { model.save() }
                else { model.current.resume() }
            }
            .alert("Вкладки", isPresented: Binding(get:{ model.warning != nil },set:{ if !$0 { model.warning = nil } })) {
                Button("Закрыть",role:.cancel){}
            } message: { Text(model.warning ?? "") }
    }
}


private enum Panel: String, Identifiable {
    case settings, modules, standalone, share, downloads, storage, recovery, database, assets
    var id: String { rawValue }
}

private struct BrowserScreen: View {
    @ObservedObject var tab: BrowserTab
    @EnvironmentObject private var workspace: BrowserWorkspace
    let count: Int
    let showTabs: () -> Void
    let launch: (URL) -> Void
    let exitPreview: () -> Void
    @State private var address = ""
    @FocusState private var focused: Bool
    @State private var importFiles = false
    @State private var panel: Panel?
    @State private var finding = false
    @State private var keyword = ""
    @State private var noMatch = false
    @State private var pendingLaunch: URL?
    @State private var pinNotice = false
    @State private var frameNotice = false

    private func startPWA(_ raw: String) {
        guard tab.javaScript else {
            tab.message = "Для режима PWA включите JavaScript в настройках."
            return
        }
        do { launch(try Documents.address(raw, allowHTTP: tab.preferences.allowHTTP)) }
        catch { tab.message = error.localizedDescription }
    }

    private var preferredTheme: ColorScheme? {
        switch tab.preferences.theme {
        case .light: return .light
        case .dark: return .dark
        case .automatic: return nil
        }
    }

    var body: some View {
        browserWithPanels
            .preferredColorScheme(preferredTheme)
            .alert("Lens", isPresented: messagePresented) {
                Button("Закрыть", role: .cancel) {}
            } message: { Text(tab.message ?? "") }
            .confirmationDialog("Снять главный документ и доступные фреймы этого источника?",isPresented:$frameNotice,titleVisibility:.visible) {
                Button("Сделать расширенный снимок") { tab.inspect("extended") }
                Button("Отмена",role:.cancel){}
            } message: {
                Text("Текущий DOM и встроенный код могут содержать личные данные. Дополнительных запросов к сайту нет. Перед отправкой проверьте ZIP.")
            }
            .alert("Закрепить на стартовой странице?", isPresented: $pinNotice) {
                Button("Сохранить") {
                    if let url = tab.web.url { tab.pin(url, standalone: tab.previewURL != nil) }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("На устройстве сохранятся заголовок и адрес без параметров запроса и фрагмента.")
            }
    }

    private var browserWithPanels: some View {
        browserWithPrompts
            .fullScreenCover(item: $tab.inspection) { report in
                InspectorScreen(report: report, tab: tab)
            }
            .sheet(item: $panel, onDismiss: finishPanel) { item in
                panelContent(item)
            }
            .fileImporter(isPresented: $importFiles, allowedContentTypes: [.data],
                          allowsMultipleSelection: true, onCompletion: importDocuments)
    }

    @ViewBuilder
    private func panelContent(_ item: Panel) -> some View {
        switch item {
        case .downloads: DownloadsPanel(tab: tab)
        case .assets:
            NavigationStack { AssetsPanel(tab:tab,close:{panel=nil}) }
        case .database:
            NavigationStack {
                DatabasePanel(tab:tab)
                    .toolbar { ToolbarItem(placement:.confirmationAction){ Button("Готово"){panel=nil} } }
            }
        case .storage:
            NavigationStack {
                StoragePanel(tab:tab)
                    .toolbar { ToolbarItem(placement:.confirmationAction){ Button("Готово"){panel=nil} } }
            }
        case .recovery: RecoveryPanel(tab:tab)
        case .settings: Options(tab: tab, modules: false)
        case .modules: Options(tab: tab, modules: true)
        case .standalone:
            AppPreviewPanel(tab: tab) { url in
                pendingLaunch = url
                panel = nil
            }
        case .share: WebShare(web: tab.web)
        }
    }

    private func finishPanel() {
        guard let url = pendingLaunch else { return }
        pendingLaunch = nil
        launch(url)
    }

    private func importDocuments(_ result: Result<[URL], Error>) {
        Task { @MainActor in
            tab.loadReport {
                let urls = try result.get()
                return try await Task.detached(priority: .userInitiated) {
                    try Inspection(files: Documents.localFiles(urls))
                }.value
            }
        }
    }

    private var messagePresented: Binding<Bool> {
        Binding(get: { tab.message != nil }, set: { if !$0 { tab.message = nil } })
    }

    private var departurePresented: Binding<Bool> {
        Binding(get: { tab.departure != nil }, set: { if !$0 { tab.departure = nil } })
    }

    private var downloadPresented: Binding<Bool> {
        Binding(get: { tab.pendingFile != nil }, set: { if !$0 { tab.pendingFile = nil } })
    }

    private func downloadDescription(_ file: Transfer) -> String {
        let fallback = tab.web.url?.host ?? "Загрузки"
        let folder = GameLibrary.shared.game(file.gameID)?.name ?? fallback
        let host = file.response?.url?.host ?? "Страница"
        return "\(file.name)\nПапка · \(folder)\nИсточник · \(host)"
    }

    private var browserWithPrompts: some View {
        browserContent
            .alert(tab.departure?.title ?? "Внешняя ссылка", isPresented: departurePresented,
                   presenting: tab.departure) { link in
                Button("Открыть") { tab.leave(link) }
                Button("Отмена", role: .cancel) { tab.recordLink("Отмена пользователем") }
            } message: { link in Text(link.description) }
            .alert("Сохранить файл?", isPresented: downloadPresented, presenting: tab.pendingFile) { file in
                Button("Сохранить") { GameLibrary.shared.accept(file) }
                Button("Отмена", role: .cancel) { GameLibrary.shared.cancel(file) }
            } message: { file in Text(downloadDescription(file)) }
    }

    private var browserContent: some View {
        VStack(spacing: 0) {
            if tab.pendingRestore != nil { restoredPage } else if tab.live { livePage } else { home }
            Divider()
            if !tab.live { homeBar }
            else if tab.previewURL != nil { previewBar }
            else { toolbar }
        }
        .background(Color.coal)
        .onAppear {
            tab.resume()
            address = tab.live ? tab.location : ""
        }
        .onChange(of: tab.location) { value in
            if !focused && tab.live { address = value }
        }
        .overlay {
            if tab.busy { loadingPanel }
        }
        .overlay {
            if let login = tab.loginWindow { LoginSurface(login: login).id(ObjectIdentifier(login)) }
        }
    }

    @ViewBuilder
    private var livePage: some View {
        if tab.previewURL == nil { topBar }
        if tab.loading { ProgressView(value: tab.progress).progressViewStyle(.linear) }
        if tab.showRecovery {
            HStack {
                Button { panel = .recovery } label: {
                    Label(tab.stopped ? "Страница остановлена" : "Долго загружается?", systemImage:"stethoscope")
                }
                Spacer()
                Button { tab.showRecovery = false } label: { Image(systemName:"xmark").frame(width:36,height:38) }
            }.font(.subheadline.bold()).padding(.horizontal,14).background(Color.lens.opacity(0.1))
        }
        if tab.trackingGame { recordingButton }
        BrowserSurface(web: tab.web)
        if finding { findBar }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                focused = false
                finding = false
                tab.live = false
                address = ""
            } label: {
                Image(systemName: "house").frame(width: 32, height: 44)
            }.accessibilityLabel("Стартовая страница")
            addressBar
            Button { panel = .standalone } label: {
                Text("PWA").font(.caption.bold()).frame(width: 40, height: 44)
            }.accessibilityLabel("Приложение с экрана Домой")
        }.padding(.horizontal, 10).padding(.vertical, 5)
    }

    private var recordingButton: some View {
        let name = GameLibrary.shared.game(tab.selectedGame)?.name ?? "Загрузки"
        return Button { panel = .downloads } label: {
            Label("Идёт запись · \(name)", systemImage: "record.circle")
                .font(.footnote.bold()).lineLimit(1).padding(7)
        }
    }

    private var loadingPanel: some View {
        VStack(spacing: 16) {
            ProgressView()
            Text("Подготовка данных…")
            Button("Отменить") { tab.cancel() }
        }.padding(28).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private var addressBar: some View {
        HStack(spacing: 10) {
            if tab.live && !focused && tab.web.url?.scheme == "http" {
                Image(systemName: "lock.open.fill").foregroundStyle(.orange).accessibilityLabel("HTTP без шифрования")
            } else {
                Image(systemName: !tab.persistent ? "eye.slash.fill" : (tab.live && !focused ? "globe" : "magnifyingglass")).foregroundStyle(.secondary)
            }
            TextField(tab.preferences.search != .disabled ? "Адрес или поиск" : (tab.preferences.allowHTTP ? "Адрес · HTTP или HTTPS" : "Адрес сайта · HTTPS"), text: $address)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .focused($focused).submitLabel(.go)
                .onSubmit { navigate() }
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
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(focused ? Color.lens : Color.primary.opacity(0.12)))
    }

    private var modeButton: some View {
        Menu {
            Button { _ = workspace.add(privateMode: false) } label: { Label("Обычная вкладка",systemImage:"globe") }
            Button { _ = workspace.add(privateMode: true) } label: { Label("Приватная вкладка",systemImage:"eye.slash") }
            Button { panel = .assets } label: { Label("Файлы игры",systemImage:"folder.fill") }
            Button { panel = .database } label: { Label("База игры", systemImage:"tray.full.fill") }
            Button { panel = .storage } label: { Label("Хранилище",systemImage:"externaldrive") }
            Button { panel = .settings } label: { Label("Настройки",systemImage:"slider.horizontal.3") }
        } label: {
            HStack(spacing:6) {
                Image(systemName:tab.persistent ? "internaldrive" : "eye.slash")
                Text(tab.storageLabel).font(.caption.bold())
                Image(systemName:"chevron.down").font(.caption2)
            }.padding(.horizontal,12).frame(minHeight:40)
                .foregroundStyle(tab.persistent ? Color.lens : Color.purple)
                .background((tab.persistent ? Color.lens : Color.purple).opacity(0.13),in:Capsule())
        }
    }

    private var restoredPage: some View {
        VStack(spacing:18) {
            HStack {
                Label("Lens",systemImage:"viewfinder.circle.fill").font(.title2.bold()).foregroundStyle(Color.lens)
                Spacer()
                modeButton
            }
            Spacer()
            Image(systemName:tab.previewURL == nil ? "rectangle.stack.fill" : "app.badge.fill")
                .font(.system(size:44)).foregroundStyle(Color.lens)
            Text(tab.previewURL == nil ? "Последняя вкладка" : "Приложение PWA").font(.subheadline).foregroundStyle(.secondary)
            Text(tab.displayHost).font(.title2.bold()).multilineTextAlignment(.center)
            Text(tab.location).font(.footnote.monospaced()).lineLimit(4).foregroundStyle(.secondary).textSelection(.enabled)
            Button { tab.continuePage() } label: {
                Label("Продолжить",systemImage:"arrow.right.circle.fill")
                    .font(.headline).frame(maxWidth:.infinity,minHeight:50).foregroundStyle(Color.coal)
                    .background(Color.lens,in:RoundedRectangle(cornerRadius:16))
            }
            Button("Закрыть вкладку") { workspace.close(tab) }
            Spacer()
            Text("При продолжении страница загрузится заново. Автозапуск доступен в настройках вкладок.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(22).frame(maxWidth:580)
    }

    private var addressLaunchpad: some View {
        VStack(spacing:12) {
            addressBar
            Button { navigate() } label: {
                HStack {
                    Text(tab.preferences.search == .disabled ? "Открыть сайт" : "Перейти или найти").font(.headline)
                    Spacer()
                    Image(systemName:"arrow.right").font(.headline)
                }.padding(.horizontal,18).frame(minHeight:50).foregroundStyle(Color.coal)
                    .background(Color.lens,in:RoundedRectangle(cornerRadius:15))
            }
            HStack(spacing:10) {
                shortcut("Исходник","doc.text") { focused = false; tab.fetch(address) }
                shortcut("Как PWA","app.badge") { focused = false; startPWA(address) }
            }
            if !tab.persistent {
                Label("Данные сайта исчезнут при закрытии. Загрузки и ваши закладки останутся.",systemImage:"eye.slash")
                    .font(.caption).foregroundStyle(.secondary)
            } else if tab.preferences.pwaSession == .temporary {
                Button("PWA настроены как приватные. Изменить") { panel = .settings }.font(.caption)
            }
        }
        .padding(14).background(LinearGradient(colors:[Color.lens.opacity(0.13), Color.panel.opacity(0.6)],
                                             startPoint:.topLeading,endPoint:.bottomTrailing),
                                  in:RoundedRectangle(cornerRadius:23))
        .overlay(RoundedRectangle(cornerRadius:23).stroke(Color.lens.opacity(0.16)))
    }

    @ViewBuilder private var lastClosed: some View {
        if tab.persistent, let mark = workspace.closed.first {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text("Недавно закрыто").font(.headline)
                    Spacer()
                    Button("Вкладки",action:showTabs).font(.footnote.bold())
                }
                Button { _ = workspace.reopen(mark) } label: {
                    HStack(spacing:12) {
                        Image(systemName:mark.isPWA ? "app.badge" : "clock.arrow.circlepath")
                            .font(.title3).foregroundStyle(Color.lens).frame(width:36,height:36)
                            .background(Color.lens.opacity(0.12),in:RoundedRectangle(cornerRadius:11))
                        VStack(alignment:.leading,spacing:4) {
                            Text(mark.host).font(.subheadline.bold()).lineLimit(1)
                            Text(mark.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName:"arrow.up.right").font(.caption)
                    }.padding(13).background(Color.panel,in:RoundedRectangle(cornerRadius:16))
                }.buttonStyle(.plain)
                .contextMenu { Button("Убрать из списка",role:.destructive){workspace.forget(mark)} }
            }
        }
    }

    private func navigate() {
        focused = false
        tab.open(tab.preferences.search.destination(address))
    }


    private var home: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Label("Lens",systemImage:"viewfinder.circle.fill").font(.title.bold()).foregroundStyle(Color.lens)
                    Spacer()
                    modeButton
                }.padding(.top,8)
                if !tab.location.isEmpty {
                    Button { tab.live = true; address = tab.location } label: {
                        HStack(spacing:12) {
                            Image(systemName:"arrow.uturn.left.circle.fill").font(.title)
                            VStack(alignment:.leading,spacing:3) {
                                Text("Вернуться во вкладку").font(.footnote)
                                Text(tab.title).foregroundStyle(.primary).font(.headline).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName:"chevron.right")
                        }.padding(14).background(Color.lens.opacity(0.10),in:RoundedRectangle(cornerRadius:16))
                    }
                }
                addressLaunchpad
                lastClosed
                if !tab.pins.isEmpty {
                    Text("Закреплено").font(.headline)
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:10) {
                            ForEach(tab.pins) { pin in
                                Button {
                                    if pin.standalone { startPWA(pin.address) }
                                    else { address = pin.address; tab.open(address) }
                                } label: {
                                    VStack(alignment:.leading,spacing:7) {
                                        Label(pin.standalone ? "PWA" : "Сайт",systemImage:pin.standalone ? "app.badge" : "bookmark")
                                            .font(.caption.bold())
                                        Text(pin.name).font(.subheadline.bold()).lineLimit(1).foregroundStyle(.primary)
                                        Text(URL(string:pin.address)?.host ?? pin.address).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                                    }.frame(width:138,alignment:.leading).padding(13).background(Color.panel,in:RoundedRectangle(cornerRadius:16))
                                }.contextMenu {
                                    Button(role:.destructive) { tab.unpin(pin) } label: { Label("Открепить",systemImage:"pin.slash") }
                                }
                            }
                        }
                    }
                }
                HStack {
                    Text("Инструменты").font(.headline)
                    Spacer()
                    Button { panel = .storage } label: { Label("Хранилище",systemImage:"externaldrive") }.font(.footnote.bold())
                }
                VStack(spacing:0) {
                    row("Расширения","Blur · 10 переключателей · включено \(tab.preferences.modules.count)","puzzlepiece.extension"){ panel = .modules }
                    Divider().padding(.leading,50)
                    row("Файлы игры", "Кэш, базы, объединение ZIP", "folder.fill") { panel = .assets }
                    row("База игры", "Снимки, исходники и журналы", "tray.full.fill") { panel = .database }
                    Divider().padding(.leading,50)
                    row("Загрузки", "Папки игр, источники и экспорт ZIP", "arrow.down.circle") { panel = .downloads }
                    Divider().padding(.leading,50)
                    row("Открыть файлы","ZIP Lens, HAR, PCAP, CSV, HTML, JS, CSS…","folder"){ importFiles = true }
                    Divider().padding(.leading,50)
                    row("Декодер","Base64, Hex, URL, Gzip, Unicode","curlybraces"){ tool("decode") }
                    Divider().padding(.leading,50)
                    row("Учебный пример","Попробовать инспектор без сети","scope"){ tool("overview",demo:true) }
                }.background(Color.panel,in:RoundedRectangle(cornerRadius:18))
            }.padding(.horizontal,18).padding(.vertical,14).frame(maxWidth:600)
        }.scrollDismissesKeyboard(.interactively).frame(maxWidth:.infinity)
    }

    private func shortcut(_ label: String,_ symbol: String,_ run: @escaping () -> Void) -> some View {
        Button(action:run) {
            Label(label,systemImage:symbol).font(.subheadline.bold()).foregroundStyle(.primary)
                .frame(maxWidth:.infinity,minHeight:46).background(Color.panel,in:RoundedRectangle(cornerRadius:13))
        }
    }


    private func row(_ title: String, _ detail: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.primary).font(.subheadline.bold())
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

    private func barItem(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action:action) { barLabel(title,symbol) }
    }
    private func barLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing:4) {
            Image(systemName:symbol).font(.system(size:18, weight:.semibold)).frame(height:23)
            if !tab.preferences.compactBar {
                Text(title).font(.system(size:10,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.73)
            }
        }.frame(maxWidth:.infinity,minHeight:tab.preferences.compactBar ? 44 : 54).contentShape(Rectangle())
        .accessibilityLabel(title)
    }
    private var homeBar: some View {
        HStack(spacing:0) {
            barItem("Настройки","slider.horizontal.3"){ panel = .settings }
            barItem("Расширения","puzzlepiece.extension"){ panel = .modules }
            barItem("Вкладки · \(count)","square.on.square",showTabs)
        }
    }
    private var toolbar: some View {
        HStack(spacing:0) {
            barItem("Назад","chevron.left"){ tab.web.goBack() }.disabled(!tab.back)
            barItem("Элемент","scope"){ focused = false; tab.edit() }
            barItem("Код","chevron.left.forwardslash.chevron.right"){ focused = false; tab.inspect("code") }
            barItem("Сеть","waveform.path.ecg"){ focused = false; tab.inspect("network") }
            barItem("Вкладки · \(count)","square.on.square",showTabs)
            more
        }
    }
    private var previewBar: some View {
        HStack(spacing:0) {
            barItem("Закрыть","xmark",exitPreview)
            Button { panel = .standalone } label: {
                VStack(spacing:2) {
                    Text(!tab.persistent ? "Приватно" : (tab.web.url?.scheme == "http" ? "PWA · HTTP" : "PWA ⌃")).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(tab.web.url?.scheme == "http" ? Color.orange : Color.lens).font(.caption.bold())
                    Text(tab.web.url?.host ?? tab.previewURL?.host ?? "Lens").lineLimit(1)
                        .font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,minHeight:48)
            }
            barItem("Элемент","scope"){ tab.edit() }
            barItem("Код","chevron.left.forwardslash.chevron.right"){ tab.inspect("code") }
            barItem("Запуск","stethoscope"){ panel = .recovery }
            more
        }
    }
    private var more: some View {
        Menu {
            if tab.previewURL != nil {
                Button { panel = .recovery } label: { Label("Игра не загружается?",systemImage:"stethoscope") }
            }
            Button { panel = .assets } label: { Label("Файлы игры",systemImage:"folder.fill") }
            Button { panel = .database } label: { Label("База игры", systemImage:"tray.full.fill") }
            Button { panel = .storage } label: { Label("Хранилище сайта",systemImage:"internaldrive") }
            Button { panel = .downloads } label: { Label("Загрузки", systemImage: "arrow.down.circle") }
            if tab.isGameCloud {
                Button { tab.openBlur() } label: { Label("Blur · ZIP", systemImage: "doc.zipper") }
            }
            Section("Инспектор") {
                Button { frameNotice = true } label: { Label("Снимок с фреймами",systemImage:"rectangle.stack.badge.plus") }
                Button { tab.inspect() } label: { Label("Полный снимок",systemImage:"viewfinder") }
                if tab.web.url?.scheme == "https" {
                    Button { tab.fetch(tab.location) } label: { Label("Исходный ответ · новый GET",systemImage:"doc.text") }
                }
                Button { tab.edit("tree") } label: { Label("Редактировать дерево DOM",systemImage:"list.bullet.indent") }
                if tab.baseline == nil {
                    Button { tab.rememberDOM() } label: { Label("Запомнить DOM", systemImage: "camera") }
                } else {
                    Button { tab.compareDOM() } label: { Label("Сравнить DOM", systemImage: "rectangle.split.2x1") }
                    Button { tab.forgetDOM() } label: { Label("Убрать снимок DOM", systemImage: "trash") }
                }
                Button { tab.inspect("store") } label: { Label("Хранилища и кэши",systemImage:"externaldrive") }
                Button { tab.inspect("network") } label: { Label("Сеть и журнал",systemImage:"waveform.path.ecg") }
                Button { tab.inspect("env") } label: { Label("Проверки среды в коде",systemImage:"iphone") }
            }
            Section {
                Button { panel = .modules } label: { Label("Расширения",systemImage:"puzzlepiece.extension") }
                Button { panel = .standalone } label: { Label("Экран «Домой» и PWA",systemImage:"app.badge") }
                Button { pinNotice = true } label: { Label("Закрепить в Lens",systemImage:"pin") }
                Button { panel = .share } label: { Label("Поделиться",systemImage:"square.and.arrow.up") }
                Button { finding.toggle() } label: { Label("Найти на странице",systemImage:"magnifyingglass") }
                Button { panel = .settings } label: { Label("Настройки",systemImage:"slider.horizontal.3") }
            }
            Section {
                Button { tab.web.goForward() } label: { Label("Вперёд",systemImage:"chevron.forward") }.disabled(!tab.forward)
                if tab.previewURL != nil {
                    Button { tab.web.goBack() } label: { Label("Назад",systemImage:"chevron.backward") }.disabled(!tab.back)
                    Button { tab.web.reload() } label: { Label("Обновить",systemImage:"arrow.clockwise") }
                    Button(action:showTabs) { Label("Вкладки",systemImage:"square.on.square") }
                }
                Button { importFiles = true } label: { Label("Открыть файлы",systemImage:"folder") }
                Button { tool("decode") } label: { Label("Декодер",systemImage:"curlybraces") }
            }
        } label: { barLabel("Ещё","ellipsis.circle") }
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

private struct SessionSettings: View {
    @ObservedObject var tab: BrowserTab
    private func setting<T>(_ key: WritableKeyPath<BrowserPreferences,T>) -> Binding<T> {
        Binding(get: { tab.preferences[keyPath:key] }, set: { value in tab.change { $0[keyPath:key] = value } })
    }

    var body: some View {
        Form {

        Section {
            Toggle("Восстанавливать вкладки",isOn:setting(\.restoreTabs))
            Toggle("Загружать активную при старте",isOn:setting(\.loadActive))
                .disabled(!tab.preferences.restoreTabs || tab.preferences.privateByDefault)
            Toggle("Запоминать прокрутку",isOn:setting(\.rememberPosition))
            Toggle("Начинать с приватной вкладки",isOn:setting(\.privateByDefault))
            Picker("Недавно закрытые",selection:setting(\.recentLimit)) {
                Text("Не хранить").tag(0)
                ForEach([5,10,20,30],id:\.self){ Text("\($0)").tag($0) }
            }
            Stepper("Предел вкладок · \(tab.preferences.tabLimit)",value:setting(\.tabLimit),in:4...24)
        } header: { Text("При запуске") } footer: {
            Text("Сохраняются адреса без параметров запроса и фрагмента. Фоновые вкладки загружаются при выборе. Приватные окна не восстанавливаются. Снижение предела не закрывает страницы.")
        }
        Section {
            Picker("Режим новых PWA",selection:setting(\.renderingMode)) {
                ForEach(PWARendering.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            Text(tab.preferences.renderingMode.detail).font(.footnote).foregroundStyle(.secondary)
            Picker("Хранилище новых PWA",selection:setting(\.pwaSession)) {
                ForEach(PWASession.allCases,id:\.self){ Text($0.title).tag($0) }
            }
            LabeledContent("Эта вкладка",value:tab.storageLabel)
        } header: { Text("Сеанс сайта") } footer: {
            Text(tab.preferences.pwaSession.description + " В приватной вкладке PWA всегда остаётся приватной. Выбор действует при следующем запуске PWA и не переносит существующие данные.")
        }

        }.navigationTitle("Вкладки и PWA").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DisplaySettings: View {
    @ObservedObject var tab: BrowserTab
    private func setting<T>(_ key: WritableKeyPath<BrowserPreferences,T>) -> Binding<T> {
        Binding(get: { tab.preferences[keyPath:key] }, set: { value in tab.change { $0[keyPath:key] = value } })
    }

    var body: some View {
        Form {

        Section {
            Picker("Оформление",selection:setting(\.theme)) {
                ForEach(Appearance.allCases,id:\.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Toggle("Компактная панель",isOn:setting(\.compactBar))
            Toggle("Навигация смахиванием",isOn:setting(\.swipeNavigation))
            Picker("Поиск в адресной строке",selection:setting(\.search)) {
                ForEach(SearchProvider.allCases,id:\.self){Text($0.title).tag($0)}
            }
        } header: { Text("Интерфейс") } footer: {
            Text("Поиск отключён по умолчанию. При выборе сервиса текст запроса отправляется ему после нажатия «Перейти».")
        }
        Section {
            Stepper("Общий масштаб · \(tab.preferences.zoom)%",value:setting(\.zoom),in:50...200,step:10)
            if let url = tab.web.url, let host = url.host, tab.persistent {
                Stepper("\(host) · \(tab.effectiveZoom)%",value:Binding(get:{ tab.effectiveZoom },set:{ percent in
                    tab.change { $0.setZoom(percent, for:url) }
                }),in:50...200,step:10)
                Button("Использовать общий масштаб для сайта") { tab.change { $0.setZoom(nil,for:url) } }
            }
            if let scales = tab.preferences.siteScales, !scales.isEmpty {
                Button("Сбросить масштабы сайтов · \(scales.count)") { tab.change { $0.siteScales = nil } }
            }
        } header: { Text("Размер страницы") } footer: {
            Text("Для обычных вкладок масштаб запоминается отдельно по протоколу, хосту и порту. Приватные используют общий масштаб.")
        }

        }.navigationTitle("Вид и поиск").navigationBarTitleDisplayMode(.inline)
    }
}

private struct ConnectionsSettings: View {
    @ObservedObject var tab: BrowserTab
    private func setting<T>(_ key: WritableKeyPath<BrowserPreferences,T>) -> Binding<T> {
        Binding(get: { tab.preferences[keyPath:key] }, set: { value in tab.change { $0[keyPath:key] = value } })
    }

    var body: some View {
        Form {

        Section {
            Toggle("Открывать Telegram", isOn: setting(\.telegram))
            Toggle("Переходы из скриптов", isOn: setting(\.telegramRedirects)).disabled(!tab.preferences.telegram)
            Toggle("Окно авторизации", isOn: setting(\.telegramWindow)).disabled(!tab.preferences.telegram)
            Toggle("Журнал переходов", isOn: setting(\.linkLog))
            if tab.preferences.linkLog {
                NavigationLink("События этой вкладки · \(tab.linkNotes.count)") {
                    List {
                        if tab.linkNotes.isEmpty { Text("Переходов пока нет.") }
                        ForEach(tab.linkNotes) { note in
                            VStack(alignment: .leading) {
                                Text(note.text)
                                Text(note.time, style: .time).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button("Очистить") { tab.linkNotes.removeAll() }
                    }.navigationTitle("Переходы")
                }
            }
        } header: { Text("Вход через Telegram") } footer: {
            Text("При переходе подтвердите запуск приложения, затем вернитесь в эту вкладку. Журнал хранит последние 25 решений в памяти без путей и параметров входа.")
        }
        Section {
            Picker("Переходы PWA", selection: setting(\.navigation)) {
                Text("Все сайты").tag(PWANavigation.inside)
                Text("В браузере iOS").tag(PWANavigation.browser)
                Text("Только этот сайт").tag(PWANavigation.restricted)
            }
            Toggle("Новые окна", isOn: setting(\.popups))
            Toggle("Окна из скриптов", isOn: setting(\.automaticWindows))
        } header: { Text("Переходы и окна") } footer: {
            Text("Одновременно можно открыть одно дополнительное окно для входа или перехода на сайт.")
        }
        Section {
            Toggle("Менеджер загрузок", isOn: setting(\.downloads))
        } footer: {
            Text("В «Ещё → Загрузки» создайте папку для игры. При активной записи загрузки сохраняются в неё автоматически. Запись видна на панели вкладки.")
        }

        }.navigationTitle("Ссылки и загрузки").navigationBarTitleDisplayMode(.inline)
    }
}

private struct Options: View {
    @ObservedObject var tab: BrowserTab
    let modules: Bool
    @Environment(\.dismiss) var dismiss

    private func setting<T>(_ key: WritableKeyPath<BrowserPreferences,T>) -> Binding<T> {
        Binding(get: { tab.preferences[keyPath:key] }, set: { value in tab.change { $0[keyPath:key] = value } })
    }

    @State private var confirmReset = false

    private var settingsMenu: some View {
        Group {
            Section {
                HStack(spacing:12) {
                    Image(systemName:tab.persistent ? "internaldrive.fill" : "eye.slash.fill")
                        .foregroundStyle(tab.persistent ? Color.lens : Color.purple).font(.title2)
                    VStack(alignment:.leading,spacing:4){
                        Text(tab.storageLabel).font(.headline)
                        Text(tab.persistent ? "Вкладки и данные сайтов сохраняются по правилам WebKit." : "Данные сайта временные. Откройте обычную вкладку для сохранения.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { SessionSettings(tab:tab) } label: { Label("Вкладки и PWA",systemImage:"square.on.square") }
                NavigationLink { StoragePanel(tab:tab) } label: { Label("Хранилище и данные сайтов",systemImage:"externaldrive") }
                NavigationLink { DisplaySettings(tab:tab) } label: { Label("Вид, масштаб и поиск",systemImage:"textformat.size") }
            }
            Section {
                NavigationLink { ConnectionsSettings(tab:tab) } label: { Label("Ссылки, вход и загрузки",systemImage:"link") }
                Toggle("JavaScript сайта",isOn: setting(\.javaScript))
                Toggle("Блокировать сторонние скрипты",isOn: setting(\.blockThirdParty))
                Toggle("Разрешить HTTP",isOn:setting(\.allowHTTP))
                Toggle("Внешние ссылки",isOn:setting(\.externalLinks))
            } header: { Text("Браузер") } footer: {
                Text("HTTP не шифрует данные. Изменение HTTP, JavaScript и блокировки скриптов может перезагрузить страницу.")
            }
            Section {
                Toggle("Читать код из Cache Storage",isOn:setting(\.includeCache))
                Toggle("Web Inspector через Mac",isOn:setting(\.remoteInspector))
            } header: { Text("Инспектор") } footer: {
                Text("Чтение кэша доступно в полном снимке. Подключайте только доверенный Mac.")
            }
            Section {
                Button("Сбросить настройки",role:.destructive){ confirmReset = true }
                    .confirmationDialog("Вернуть начальные настройки и убрать сохранённые маркеры?",isPresented:$confirmReset,titleVisibility:.visible) {
                        Button("Сбросить",role:.destructive) {
                            tab.applyPreferences(BrowserPreferences())
                            UserDefaults.standard.removeObject(forKey:"Lens.inspector.v2")
                        }
                    }
            } footer: { Text("Lens 3.2 · Сброс не очищает данные WebKit, загрузки и закреплённые сайты.") }
        }
    }


    var body: some View {
        NavigationStack {
            Form {
                if modules {
                    Section {
                        Button {
                            dismiss()
                            tab.openBlur()
                        } label: { Label("Blur · ZIP", systemImage: "doc.zipper") }
                            .disabled(!tab.isGameCloud)
                    } header: { Text("GameCloud · встроенное расширение") } footer: {
                        Text("На gamecloud.uz откройте меню Blur. Команда запускает панель в текущей странице и выбирает папку Blur. Загрузка доступных ресурсов начинается по нажатию «Собрать ZIP».")
                    }
                    VisualModules(tab:tab)
                    #if compiler(>=6.1)
                    if #available(iOS 18.4, *) {
                        LocalAddonPanel(tab: tab)
                        if let url = tab.web.url, let host = url.host, url.scheme == "https", tab.live {
                            Section {
                                Toggle("Lens Outline · " + (tab.outlineSite ?? host),
                                       isOn: Binding(get: { tab.outlineSite != nil }, set: { enabled in
                                    Task { await tab.setOutline(enabled, for: url) }
                                })).disabled(tab.outlineBusy)
                            } header: { Text("WebExtension для одного сайта") }
                            footer: {
                                Text("Отдельная версия подсветки форм и фреймов через WebKit. При включении вы разрешаете применять CSS на указанном хосте до закрытия вкладки. Страница перезагрузится.")
                            }
                        }
                    } else { Text("Для импорта локальных расширений требуется iOS 18.4 или новее.").font(.footnote) }
                    #endif
                } else {
                    settingsMenu
                }
            }
            .disabled(tab.configuring)
            .navigationTitle(modules ? "Расширения" : "Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Готово") { dismiss() } } }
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
                Text("Для импорта расширений откройте сайт HTTPS.")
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
            Text("\(package.label) · \(package.runsCode ? "JavaScript" : "CSS")\n\(package.paths.count) правил адресов. Расширение сможет менять страницу в этой вкладке. Скрипты могут читать и отправлять её содержимое. После подтверждения страница перезагрузится. Отключение не отменяет совершённые действия.")
        }
    }
}
#endif
