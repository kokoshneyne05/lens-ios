import SwiftUI
import WebKit

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id: UUID
    let persistent: Bool
    @Published var showRecovery = false
    @Published private(set) var stopped = false
    @Published private(set) var rendering: PWARendering = .standard
    private var watchdog: Task<Void, Never>?
    private var pendingPage: URL?

    func retry(_ mode: PWARendering) {
        endRecording()
        closeLogin()
        rendering = previewURL == nil ? .standard : mode
        showRecovery = false
        stopped = false
        web.stopLoading()
        registerScripts()
        stateChanged?()
        if web.url != nil { web.reload() }
        else if let url = pendingPage ?? lastKnownPage ?? previewURL { open(url.absoluteString) }
    }

    var stateChanged: (() -> Void)?
    @Published private(set) var pendingRestore: TabBookmark?
    private var scrollTarget: TabBookmark?
    private var lastKnownPage: URL?
    var storageLabel: String { persistent ? "На устройстве" : "Приватно" }
    var displayHost: String { web.url?.host ?? pendingRestore?.host ?? "Стартовая" }
    var effectiveZoom: Int { preferences.zoom(for: web.url, saved: persistent) }

    func bookmark(parent: UUID?) -> TabBookmark? {
        let saved = pendingRestore ?? scrollTarget
        let position = preferences.rememberPosition ? saved?.offset ?? Double(web.scrollView.contentOffset.y) : 0
        return TabBookmark(id: id, url: lastKnownPage ?? web.url ?? saved.flatMap { URL(string: $0.address) },
                           start: previewURL, persistent: persistent, parent: parent, offset: position, game: selectedGame, profile: rendering)
    }

    func continuePage() {
        guard let item = pendingRestore else { return }
        guard item.permitted(preferences), !item.isPWA || javaScript else {
            message = "Проверьте разрешение HTTP, переходы PWA и настройку JavaScript."
            return
        }
        scrollTarget = item
        pendingRestore = nil
        open(item.address)
    }

    let web: WKWebView
    let world = WKContentWorld.world(name: "Lens.Inspection")
    private var observations: [NSKeyValueObservation] = []
    @Published var location = ""
    @Published var title = "Новая вкладка"
    @Published var progress: Double = 0
    @Published var back = false
    @Published var forward = false
    @Published var live = false
    @Published var loading = false
    @Published private(set) var preferences = BrowserPreferences.read()
    @Published private(set) var pins = LaunchPin.read()
    @Published var configuring = false
    let previewURL: URL?
    var javaScript: Bool { preferences.javaScript }
    private var waitingForRules: URL?
    private var ruleGeneration = 0
    @Published var outlineSite: String?
    @Published var outlineBusy = false
    @Published var outlineError: String?
    private var outlineContext: AnyObject?
    @Published var addonLabel: String?
    private var addonContext: AnyObject?
    private var addonDirectory: AddonDirectory?
    @Published var departure: OutsideLink?
    @Published var loginWindow: LoginWindow?
    @Published var linkNotes: [LinkNote] = []
    @Published var pendingFile: Transfer?
    @Published var selectedGame: UUID?
    @Published var trackingGame = false
    var recordingID = UUID()
    var acknowledgedFrames: [String:String] = [:]
    var captureTask: Task<Void, Never>?
    let sessionMode: PWASession
    @Published var message: String?
    @Published var busy = false
    @Published var inspection: Inspection?
    @Published private(set) var baseline: Source?
    var documentID = UUID()
    private var requests: Task<Void, Never>?

    init(preview: URL? = nil, parentStore: WKWebsiteDataStore? = nil, privateTab: Bool = false,
         restoring item: TabBookmark? = nil, newIdentity: Bool = false) {
        id = newIdentity ? UUID() : (item?.id ?? UUID())
        previewURL = preview
        let config = WKWebViewConfiguration()
        let saved = BrowserPreferences.read()
        let mode = saved.session(pwa: preview != nil, privateTab: privateTab, hasParent: parentStore != nil)
        sessionMode = item == nil ? mode : .saved
        switch sessionMode {
        case .temporary: config.websiteDataStore = .nonPersistent()
        case .fromTab: config.websiteDataStore = parentStore ?? .nonPersistent()
        case .saved: config.websiteDataStore = .default()
        }
        persistent = config.websiteDataStore.isPersistent
        config.allowsInlineMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = saved.automaticWindows
        #if compiler(>=6.1)
        if #available(iOS 18.4, *) {
            let options = WKWebExtensionController.Configuration.nonPersistent()
            options.defaultWebsiteDataStore = config.websiteDataStore
            config.webExtensionController = WKWebExtensionController(configuration: options)
        }
        #endif
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        if preview != nil { rendering = item?.profile ?? saved.renderingMode }
        if let item {
            pendingRestore = item
            lastKnownPage = URL(string: item.address)
            location = item.address
            title = item.host
            if GameLibrary.shared.game(item.game) != nil { selectedGame = item.game }
        }
        registerScripts()
        web.pageZoom = CGFloat(preferences.zoom) / 100
        web.isInspectable = preferences.remoteInspector
        configureBlocking(preferences.blockThirdParty)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = saved.swipeNavigation
        web.allowsLinkPreview = false
        web.underPageBackgroundColor = .systemBackground
        observe(\.url)
        observe(\.title)
        observe(\.estimatedProgress)
        observe(\.canGoBack)
        observe(\.canGoForward)
        observe(\.isLoading)
    }

    private func observe<T>(_ key: KeyPath<WKWebView, T>) {
        observations.append(web.observe(key, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.sync() }
        })
    }

    private func sync() {
        guard pendingRestore == nil else { return }
        let previous = location
        location = web.url?.absoluteString ?? lastKnownPage?.absoluteString ?? ""
        if let page = web.url, !web.isLoading, Documents.webPage(page, allowHTTP: true) {
            lastKnownPage = page
            if location != previous { stateChanged?() }
        }
        title = web.title.flatMap { $0.isEmpty ? nil : $0 } ?? web.url?.host ?? "Новая вкладка"
        back = web.canGoBack
        forward = web.canGoForward
        loading = web.isLoading
        progress = web.estimatedProgress
    }

    static func tool(_ name: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Tools")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private func registerScripts() {
        let controller = web.configuration.userContentController
        controller.removeAllUserScripts()
        if rendering == .clean { return }
        if rendering == .standard, let source = Self.tool("Observe") {
            let scope = """
            (() => {
              try { if (self !== top && (location.origin === 'null' || location.origin !== top.location.origin)) return }
              catch { return }
              \(source)
            })()
            """
            controller.addUserScript(WKUserScript(source: scope, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: world))
        }
        let extensions = preferences.modules.intersection(["streams", "calls"]).sorted()
        if rendering == .standard, !extensions.isEmpty, let source = Self.tool("Traffic"),
           let encoded = try? JSONEncoder().encode(extensions) {
            let code = "(() => {const lensTraffic=" + String(decoding: encoded, as: UTF8.self) + ";\n" + source + "\n})();"
            controller.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
        }
        if rendering == .standard, let source = Self.tool("Modules"),
           let data = try? JSONEncoder().encode(preferences.modules.sorted()) {
            let code = source + "\n;globalThis.__lensModules(" + String(decoding: data, as: UTF8.self) + ");"
            controller.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: world))
        }
        if let previewURL, let source = Self.tool("Standalone"),
           let encoded = try? JSONEncoder().encode(Documents.redacted(previewURL)) {
            let light = rendering == .light ? "true" : "false"
            let all = preferences.navigation == .inside ? "true" : "false"
            let code = """
            (() => {
            const lensLight=\(light), lensAllSites=\(all), lensPreviewURL=\(String(decoding: encoded, as: UTF8.self));
            \(source)
            })();
            """
            controller.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
        }
    }

    func applyPreferences(_ value: BrowserPreferences, save: Bool = true) {
        let previous = preferences
        preferences = value
        if save { preferences.save() }
        if !value.linkLog { linkNotes.removeAll() }
        if loginWindow?.general == true {
            if !value.popups { closeLogin() }
        } else if !value.telegram || !value.telegramWindow { closeLogin() }
        if !value.downloads { endRecording() }
        web.pageZoom = CGFloat(effectiveZoom) / 100
        web.allowsBackForwardNavigationGestures = value.swipeNavigation
        if save { stateChanged?() }
        web.isInspectable = value.remoteInspector
        web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = value.automaticWindows
        if previous.modules != value.modules || previous.navigation != value.navigation {
            registerScripts()
            applyModules()
        }
        let trafficChanged = !previous.modules.symmetricDifference(value.modules).isDisjoint(with: ["streams", "calls"])
        if previous.blockThirdParty != value.blockThirdParty || previous.allowHTTP != value.allowHTTP {
            configureBlocking(value.blockThirdParty)
        } else if (previous.javaScript != value.javaScript || trafficChanged), web.url != nil {
            web.reload()
        }
    }

    func change(_ update: (inout BrowserPreferences) -> Void) {
        var next = preferences
        update(&next)
        applyPreferences(next)
    }

    func resume() {
        pins = LaunchPin.read()
        let settings = BrowserPreferences.read()
        if settings != preferences { applyPreferences(settings, save: false) }
    }

    func pin(_ url: URL, standalone: Bool) {
        let item = LaunchPin(name: title, url: url, standalone: standalone)
        pins.removeAll { $0.address == item.address && $0.standalone == item.standalone }
        pins.insert(item, at: 0)
        LaunchPin.save(pins)
    }

    func unpin(_ pin: LaunchPin) {
        pins.removeAll { $0.id == pin.id }
        LaunchPin.save(pins)
    }

    private func applyModules() {
        guard rendering == .standard else { return }
        guard web.url != nil, let source = Self.tool("Modules") else { return }
        let code = source + "\n globalThis.__lensModules(keys); return true;"
        web.callAsyncJavaScript(code, arguments: ["keys": preferences.modules.sorted()], in: nil, in: world) { _ in }
    }

    private func domSource(_ name: String) async throws -> Source {
        guard let url = Bundle.main.url(forResource: "Capture", withExtension: "js"), let page = web.url else {
            throw LensError("Откройте страницу и дождитесь её загрузки.")
        }
        let currentID = documentID
        let script = try String(contentsOf: url, encoding: .utf8)
        let result = try await web.callAsyncJavaScript(script, arguments: [
            "includeCache": false, "quickCode": true, "onlyHTML": true
        ], in: nil, contentWorld: world)
        guard page == web.url, currentID == documentID, let html = result as? String else {
            throw LensError("Страница изменилась во время съёмки.")
        }
        guard !html.isEmpty else { throw LensError("Для сравнения нужен DOM до 2,5 млн символов.") }
        return Source(name: name, text: html, url: Documents.redacted(page), mime: "text/html", role: "dom")
    }

    func rememberDOM() {
        guard !busy else { return }
        busy = true
        requests = Task {
            defer { busy = false }
            do {
                let snapshot = try await domSource("До.html")
                try Task.checkCancellation()
                baseline = snapshot
                message = "Снимок готов. Измените страницу и выберите «Ещё» → «Сравнить DOM»."
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    func forgetDOM() { baseline = nil }

    func compareDOM() {
        guard let baseline else { return }
        loadReport { [self] in
            let current = try await domSource("После.html")
            return try Inspection(files: [baseline, current], section: "compare")
        }
    }

    func edit(_ command: String = "pick") {
        guard let source = Self.tool("Workbench"), let url = web.url else {
            message = "Дождитесь загрузки страницы."
            return
        }
        let code = source + "\n globalThis.__lensWorkbench(command); return true;"
        Task {
            do {
                _ = try await web.callAsyncJavaScript(code, arguments: ["command":command], in: nil, contentWorld: world)
            } catch {
                if url == web.url { message = "Не удалось открыть редактор. " + error.localizedDescription }
            }
        }
    }

    func status() async throws -> DisplayStatus {
        guard let source = Self.tool("Status"), let page = web.url else { throw LensError("Откройте страницу.") }
        let result = try await web.callAsyncJavaScript(source, arguments: [:], in: nil, contentWorld: .page)
        guard page == web.url, let json = result as? String, json.utf8.count < 32000 else {
            throw LensError("Не удалось прочитать режим страницы.")
        }
        return try JSONDecoder().decode(DisplayStatus.self, from: Data(json.utf8))
    }

    func open(_ raw: String) {
        do {
            if let url = URL(string: raw), TelegramLink.classify(url) == .app, preferences.telegram {
                offer(url, action: .telegram)
                return
            }
            if let external = try Documents.external(raw) {
                guard preferences.externalLinks else {
                    throw LensError("Включите «Настройки → Внешние ссылки».")
                }
                offer(external, action: .normal)
                return
            }
            let url = try Documents.address(raw, allowHTTP: preferences.allowHTTP)
            if let previewURL, preferences.navigation != .inside, !Documents.sameOrigin(previewURL, url) {
                throw LensError("Откройте другой сайт в обычной вкладке.")
            }
            pendingPage = url
            location = url.absoluteString
            live = true
            if configuring { waitingForRules = url }
            else { web.load(URLRequest(url: url)) }
        } catch { message = error.localizedDescription }
    }

    private func configureBlocking(_ enabled: Bool) {
        let controller = web.configuration.userContentController
        ruleGeneration += 1
        let request = ruleGeneration
        func proceed() {
            configuring = false
            if let waitingForRules {
                self.waitingForRules = nil
                open(waitingForRules.absoluteString)
            } else if let url = web.url, Documents.webPage(url, allowHTTP: preferences.allowHTTP) {
                web.reload()
            } else if web.url?.scheme == "http" {
                web.stopLoading()
                message = "Новые загрузки HTTP отключены. Закройте вкладку, чтобы завершить работу уже открытой страницы."
            }
        }
        var filters = [String]()
        if enabled {
            filters.append(#"{"trigger":{"url-filter":".*","resource-type":["script"],"load-type":["third-party"]},"action":{"type":"block"}}"#)
        }
        if !preferences.allowHTTP {
            filters.append(#"{"trigger":{"url-filter":"^http://"},"action":{"type":"block"}}"#)
        }
        if filters.isEmpty {
            controller.removeAllContentRuleLists()
            proceed()
            return
        }
        configuring = true
        let rules = "[" + filters.joined(separator: ",") + "]"
        let identifier = "Lens.Rules.\(enabled).\(preferences.allowHTTP)"
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier,
                                                              encodedContentRuleList: rules) { [weak self] list, error in
            guard let self, self.ruleGeneration == request else { return }
            guard let list else {
                self.configuring = false
                self.waitingForRules = nil
                self.message = error?.localizedDescription ?? "Не удалось создать правило."
                // Keep the last working rules. Navigation still checks the scheme.
                return
            }
            controller.removeAllContentRuleLists()
            controller.add(list)
            proceed()
        }
    }


    #if compiler(>=6.1)
    @available(iOS 18.4, *)
    func setAddon(_ package: Addon?) async {
        guard !outlineBusy else { return }
        outlineBusy = true
        outlineError = nil
        defer { outlineBusy = false }
        do {
            guard let controller = web.configuration.webExtensionController else {
                throw LensError("WebKit не создал контроллер расширений.")
            }
            if let package {
                guard addonContext == nil, package.site == web.url, let host = package.site.host else {
                    throw LensError("Страница изменилась. Выберите расширение заново.")
                }
                let directory = try AddonDirectory(package)
                let module = try await WKWebExtension(resourceBaseURL: directory.url)
                if let error = module.errors.first { throw error }
                guard web.url == package.site, !module.hasBackgroundContent, module.requestedPermissions.isEmpty,
                      module.optionalPermissions.isEmpty, module.hasInjectedContent else {
                    throw LensError("Проверьте страницу, содержимое и разрешения пакета.")
                }
                let context = WKWebExtensionContext(for: module)
                context.hasAccessToPrivateData = true
                let pattern = try WKWebExtension.MatchPattern(string: "https://\(host)/*")
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
                try controller.load(context)
                addonDirectory = directory
                addonContext = context
                addonLabel = package.label + " · " + host
            } else {
                if let context = addonContext as? WKWebExtensionContext { try controller.unload(context) }
                addonLabel = nil
                addonContext = nil
                addonDirectory = nil
            }
            if live { web.reload() }
        } catch { outlineError = error.localizedDescription }
    }

    @available(iOS 18.4, *)
    func setOutline(_ enabled: Bool, for site: URL) async {
        guard !outlineBusy else { return }
        outlineBusy = true
        outlineError = nil
        defer { outlineBusy = false }
        do {
            guard let controller = web.configuration.webExtensionController else {
                throw LensError("WebKit не создал контроллер расширений.")
            }
            if !enabled {
                if let context = outlineContext as? WKWebExtensionContext {
                    try controller.unload(context)
                }
                outlineContext = nil
                outlineSite = nil
            } else {
                guard site.scheme == "https", let host = site.host, site == web.url,
                      let folder = Bundle.main.resourceURL?.appendingPathComponent("Tools/Outline", isDirectory: true)
                else { throw LensError("Для подсветки откройте страницу HTTPS.") }
                let module = try await WKWebExtension(resourceBaseURL: folder)
                guard site == web.url else { throw LensError("Страница изменилась. Повторите выбор.") }
                let context = WKWebExtensionContext(for: module)
                // The user explicitly grants access to this host in this private tab.
                context.hasAccessToPrivateData = true
                let pattern = try WKWebExtension.MatchPattern(string: "https://\(host)/*")
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
                try controller.load(context)
                outlineContext = context
                outlineSite = host
            }
            if live { web.reload() }
        } catch { outlineError = error.localizedDescription }
    }
    #endif

    func loadReport(_ work: @escaping @MainActor () async throws -> Inspection) {
        guard !busy else { return }
        busy = true
        requests = Task { [weak self] in
            defer { self?.busy = false }
            do {
                let report = try await work()
                try Task.checkCancellation()
                self?.inspection = report
            } catch {
                if !Task.isCancelled { self?.message = error.localizedDescription }
            }
        }
    }

    func cancel() { requests?.cancel() }

    func fetch(_ raw: String) {
        loadReport {
            let url = try Documents.address(raw)
            let file = try await Documents.download(url)
            return try Inspection(files: [file], section: "code")
        }
    }

    func inspect(_ section: String = "overview") {
        let currentID = documentID
        loadReport { [self] in
            let json = try await snapshot(section, currentID: currentID)
            return Inspection(json: json, section: section == "extended" ? "overview" : section, documentID: currentID)
        }
    }

    func snapshot(_ section: String, currentID: UUID, networkOnly: Bool = false, cacheChoice: Bool? = nil) async throws -> String {
        guard currentID == documentID else { throw LensError("Открыт другой документ. Сделайте новый снимок.") }
        let includeCache = cacheChoice ?? preferences.includeCache
        let trace = cacheChoice == nil && rendering == .standard && !preferences.modules.isDisjoint(with: ["streams", "calls"])
        guard let url = Bundle.main.url(forResource: "Capture", withExtension: "js"),
              let page = web.url, Documents.webPage(page, allowHTTP: preferences.allowHTTP) else {
            throw LensError("Откройте разрешённую страницу и дождитесь её загрузки.")
        }
        let script = try String(contentsOf: url, encoding: .utf8)
        var traceJSON = ""
        if trace {
            // Treat the page world as untrusted. Never give it a native message handler.
            let data = try? await web.callAsyncJavaScript("return globalThis.__lensTraffic?.();",
                                                         arguments: [:], in: nil, contentWorld: .page)
            if let text = data as? String, text.utf8.count <= 9_000_000 { traceJSON = text }
        }
        let result = try await web.callAsyncJavaScript(script, arguments: [
            "includeCache":includeCache, "frameAudit":section == "extended" || section == "network", "quickCode":section == "code" || section == "network",
            "trafficJSON":traceJSON, "traceEnabled":trace, "networkOnly":networkOnly
        ], in: nil, contentWorld: world)
        guard let json = result as? String, web.url == page, currentID == documentID else {
            throw LensError("Страница изменилась во время съёмки. Повторите проверку.")
        }
        return json
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let main = navigationAction.targetFrame?.isMainFrame ?? true
        if main { preferences.allowsContentJavaScript = javaScript }
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }
        let clicked = navigationAction.navigationType == .linkActivated
        let trustedSource = trusted(navigationAction.sourceFrame)
        let popup = navigationAction.targetFrame == nil
        let settings = self.preferences
        let outside = previewURL.map { !Documents.sameOrigin($0, url) } ?? false
        if popup && url.absoluteString == "about:blank" && trustedSource && (settings.popups || (settings.telegram && settings.telegramWindow)) {
            decisionHandler(.allow, preferences)
            return
        }
        // Run this before the PWA origin check, including script-driven deep links.
        if (web.url != nil || previewURL != nil) && (outside || TelegramLink.classify(url) != nil) {
            let action = LinkAction.route(url, preferences: settings, pwa: outside, trustedFrame: trustedSource,
                                          clicked: clicked, main: main)
            switch action {
            case .telegram, .browser:
                decisionHandler(.cancel, preferences)
                offer(url, action: action)
                return
            case .login:
                if popup {
                    decisionHandler(.allow, preferences)
                } else {
                    decisionHandler(.cancel, preferences)
                    let config = WKWebViewConfiguration()
                    config.websiteDataStore = web.configuration.websiteDataStore
                    if let window = login(config, popup: false) { window.web.load(navigationAction.request) }
                    else { message = "Для окна входа требуется сайт HTTPS." }
                }
                return
            case .denied:
                decisionHandler(.cancel, preferences)
                recordLink("Telegram · остановлено правилами входа")
                if main { message = "Проверьте «Настройки → Ссылки, вход и загрузки → Вход через Telegram» или нажмите ссылку на странице вручную." }
                return
            case .normal: break
            }
        }
        if main && navigationAction.shouldPerformDownload && trustedSource && settings.downloads &&
            GameFiles.canDownload(url, allowHTTP: settings.allowHTTP) {
            decisionHandler(.download, preferences)
            return
        }
        guard Documents.webPage(url, allowHTTP: settings.allowHTTP) ||
                (!main && ["about", "data", "blob"].contains(url.scheme ?? "")) else {
            decisionHandler(.cancel, preferences)
            if main, navigationAction.sourceFrame.isMainFrame, settings.externalLinks, let external = try? Documents.external(url.absoluteString) {
                offer(external, action: .normal)
            } else if main {
                recordLink("Заблокирована схема · " + String((url.scheme ?? "").prefix(30)))
                message = url.scheme == "http" ? "Включите «Настройки → Разрешить HTTP»." :
                    "Ссылка не разрешена. Проверьте раздел «Протоколы» в настройках."
            }
            return
        }
        if main && outside && settings.navigation != .inside {
            recordLink("Переход за пределы PWA остановлен")
            message = "Внешний переход остановлен. Выберите «Настройки → Ссылки, вход и загрузки → Переходы PWA → Все сайты»."
            decisionHandler(.cancel, preferences)
            return
        }
        if popup {
            decisionHandler(settings.popups ? .allow : .cancel, preferences)
            if !settings.popups { recordLink("Новые окна отключены") }
            return
        }
        if main && outside { recordLink("Переход внутри PWA · " + (url.host ?? "")) }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame {
            let response = navigationResponse.response
            let disposition = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
            if preferences.downloads, let url = response.url,
               GameFiles.canDownload(url, allowHTTP: preferences.allowHTTP),
               !navigationResponse.canShowMIMEType || disposition?.lowercased().hasPrefix("attachment") == true {
                decisionHandler(.download)
                return
            }
            guard let url = navigationResponse.response.url,
                  Documents.webPage(url, allowHTTP: preferences.allowHTTP),
                  preferences.navigation == .inside || (previewURL.map({ Documents.sameOrigin($0, url) }) ?? true) else {
                message = "Конечный адрес не разрешён в этой вкладке."
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        stopped = false
        showRecovery = false
        watchdog?.cancel()
        if previewURL != nil {
            watchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self, self.web.isLoading else { return }
                self.showRecovery = true
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        documentID = UUID()
        lastKnownPage = webView.url
        pendingPage = nil
        webView.pageZoom = CGFloat(effectiveZoom) / 100
        stateChanged?()
        baseline = nil
        departure = nil
        closeLogin()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        watchdog?.cancel()
        showRecovery = false
        sync()
        applyModules()
        if let target = scrollTarget, let page = webView.url, preferences.rememberPosition,
           Documents.redacted(page) == target.address, target.offset > 0 {
            let scroll = webView.scrollView
            let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: 0, y: min(maximum, CGFloat(target.offset))), animated: false)
        }
        scrollTarget = nil
        stateChanged?()
        if trackingGame { scheduleCapture() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        let failure = error as NSError
        if failure.code != NSURLErrorCancelled && !(failure.domain == "WebKitErrorDomain" && failure.code == 102) {
            watchdog?.cancel()
            showRecovery = true
            message = error.localizedDescription
        }
        sync()
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        watchdog?.cancel()
        endRecording()
        stopped = true
        showRecovery = true
        message = "WebKit остановил процесс страницы. Откройте диагностику запуска, чтобы перезагрузить её. Lens не очищал хранилище."
    }
}

struct BrowserSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
