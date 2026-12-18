import SwiftUI
import WebKit

private struct VisualTool: Identifiable {
    let id: String
    let icon: String
    let name: String
    let summary: String
    init(_ id: String, _ icon: String, _ name: String, _ summary: String) {
        self.id = id
        self.icon = icon
        self.name = name
        self.summary = summary
    }
}

struct VisualModules: View {
    @ObservedObject var tab: BrowserTab
    private let items = [
        VisualTool("streams","waveform","Потоки","WebSocket, EventSource и WebTransport. Адреса, состояния и счётчики доступных сообщений в разделе «Сеть»."),
        VisualTool("calls","arrow.left.arrow.right","Вызовы API","Адреса вызовов fetch, XHR и sendBeacon, включая незавершённые попытки. Без тел и заголовков."),
        VisualTool("frames","rectangle.dashed","Фреймы и формы","Оранжевый контур фреймов, бирюзовый у форм, фиолетовый у полей пароля."),
        VisualTool("layout","square.grid.3x3","Границы блоков","Сетка размеров всех видимых элементов."),
        VisualTool("links","link","Ссылки","Подчёркивает абсолютные веб-адреса и выделяет открытие в новом окне."),
        VisualTool("accessibility","accessibility","Проверка подписей","Показывает изображения без alt и некоторые поля без явной подписи."),
        VisualTool("motion","pause.circle","Пауза анимаций","Приостанавливает CSS-анимации и переходы."),
        VisualTool("reading","textformat.size","Чтение","Увеличивает текст и межстрочное расстояние."),
        VisualTool("images","photo","Скрыть изображения","Убирает из вида картинки и видео, сохраняя их место."),
        VisualTool("contrast","circle.lefthalf.filled","Оттенки серого","Показывает медиафайлы без цвета.")
    ]

    var body: some View {
        Section {
            ForEach(items) { tool in
                Toggle(isOn: Binding(get: { tab.preferences.modules.contains(tool.id) }, set: { enabled in
                    tab.change { value in
                        if enabled { value.modules.insert(tool.id) }
                        else { value.modules.remove(tool.id) }
                    }
                })) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: tool.icon).foregroundStyle(Color.lens).frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tool.name).font(.subheadline.bold())
                            Text(tool.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !tab.preferences.modules.isEmpty {
                Button("Выключить все встроенные") { tab.change { $0.modules = [] } }
            }
        } header: {
            Text("Встроенные · \(tab.preferences.modules.count) из \(items.count)")
        } footer: {
            Text("Первые два модуля перезагружают страницу и оборачивают API главного окна. Сайт видит эти изменения и может повлиять на журнал. Настройки сохраняются для обычных и PWA-вкладок.")
        }
    }
}

struct WebShare: UIViewControllerRepresentable {
    let web: WKWebView
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [web], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct AppPreviewPanel: View {
    @ObservedObject var tab: BrowserTab
    var launch: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var status: DisplayStatus?
    @State private var manifest: WebManifest?
    @State private var failure: String?
    @State private var loading = false
    @State private var copied = false

    private var manifestURL: URL? {
        guard let page = tab.web.url, let s = status, !s.manifest.isEmpty,
              let url = try? Documents.address(s.manifest), Documents.sameOrigin(page, url)
        else { return nil }
        return url
    }

    private func readManifest(_ url: URL) {
        loading = true
        failure = nil
        let page = tab.web.url
        Task {
            defer { loading = false }
            do {
                let file = try await Documents.download(url)
                guard page == tab.web.url else { return }
                guard (200...299).contains(file.status ?? 0) else { throw LensError("HTTP \(file.status ?? 0)") }
                manifest = try JSONDecoder().decode(WebManifest.self, from: Data(file.text.utf8))
            } catch { failure = "Манифест недоступен. " + error.localizedDescription }
        }
    }

    private func line(_ label: String, _ enabled: Bool) -> some View {
        HStack {
            Text(label).font(.system(.footnote, design: .monospaced))
            Spacer()
            Text(enabled ? "true" : "false").foregroundStyle(enabled ? Color.lens : Color.secondary)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let url = tab.web.url {
                    Section {
                        if tab.previewURL == nil {
                            Button { launch(url) } label: { Label("Открыть в режиме PWA", systemImage: "app.badge") }
                                .disabled(!tab.javaScript)
                        }
                        Button {
                            tab.pin(url, standalone: true)
                        } label: {
                            Label(tab.pins.contains { $0.address == Documents.redacted(url) && $0.standalone } ?
                                  "Закреплено в Lens" : "Закрепить как приложение в Lens", systemImage: "pin")
                        }
                    } header: { Text(url.host ?? "Сайт") } footer: {
                        Text(tab.javaScript ? "Режим хранения выбран в настройках PWA. Проверяются standalone и доступные стили сайта. Нет общей сессии с Safari. В закреплённом адресе сохраняется путь без параметров." : "Для имитации режима приложения включите JavaScript в настройках.")
                    }
                    Section("Сеанс") {
                        LabeledContent("Эта вкладка", value:tab.storageLabel)
                        if tab.previewURL != nil {
                            LabeledContent("Режим", value:tab.rendering.title)
                            Text(tab.rendering.detail).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Picker("Режим PWA",selection:Binding(get:{tab.preferences.renderingMode},
                                set:{ mode in tab.change { $0.renderingMode = mode } })) {
                                ForEach(PWARendering.allCases,id:\.self) { Text($0.title).tag($0) }
                            }
                            Text(tab.preferences.renderingMode.detail).font(.footnote).foregroundStyle(.secondary)
                            Text(tab.persistent ? tab.preferences.pwaSession.description : "PWA из приватной вкладки также будет приватной.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section("Что видит страница сейчас") {
                        if let status {
                            line("navigator.standalone", status.standalone)
                            line("display-mode: standalone", status.media)
                            line("apple-web-app-capable", status.apple.lowercased() == "yes")
                            line("apple-touch-icon", !status.icon.isEmpty)
                        }
                        Button("Обновить показания") { Task { await updateStatus() } }
                        if let failure { Text(failure).font(.footnote).foregroundStyle(.orange) }
                    }
                    manifestSection(url)
                    Section {
                        Button { openURL(url) } label: { Label("Открыть в браузере iOS", systemImage: "safari") }
                        Button {
                            UIPasteboard.general.setItems([["public.utf8-plain-text":url.absoluteString]],
                                options:[.localOnly:true, .expirationDate:Date().addingTimeInterval(120)])
                            copied = true
                        } label: { Label(copied ? "Скопировано" : "Скопировать адрес для Safari", systemImage: "doc.on.doc") }
                    } header: { Text("Настоящий значок на iPhone") } footer: {
                        Text("Откройте доверенный сайт в Safari. Нажмите «Поделиться» → «На экран Домой». Если есть переключатель открытия как веб-приложения, включите его. Проверьте адрес перед передачей. Данные и правки Lens не переносятся.")
                    }
                } else { Text("Сначала откройте сайт.") }
            }
            .navigationTitle("Экран «Домой»").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task(id: tab.location) { await updateStatus() }
        }
    }

    @ViewBuilder private func manifestSection(_ url: URL) -> some View {
        Section {
            if let source = manifestURL {
                Text(Documents.redacted(source)).font(.caption.monospaced()).textSelection(.enabled)
                if let manifest {
                    Text(manifest.name ?? manifest.short_name ?? "Имя не задано")
                    Text("display · " + (manifest.display ?? "browser"))
                    if let start = manifest.launchAddress(relativeTo: source, page: url) {
                        Text("start_url · " + Documents.redacted(start)).font(.footnote.monospaced())
                        Button("Запустить с адреса из манифеста") { launch(start) }.disabled(!tab.javaScript)
                    }
                } else if loading { ProgressView() }
                else { Button("Прочитать манифест без cookies") { readManifest(source) } }
            } else {
                Text(url.scheme == "http" ? "Отдельная загрузка манифеста требует HTTPS." :
                     status?.manifest.isEmpty == false ? "Манифест находится вне текущего сайта." : "На странице не найден манифест.")
                    .foregroundStyle(.secondary)
            }
        } header: { Text("Манифест PWA") }
    }

    private func updateStatus() async {
        manifest = nil
        status = nil
        failure = nil
        do { status = try await tab.status() }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
