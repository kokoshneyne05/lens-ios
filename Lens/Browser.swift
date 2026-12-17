import SwiftUI
import WebKit

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let web: WKWebView
    private let world = WKContentWorld.world(name: "Lens.Inspection")
    private var observations: [NSKeyValueObservation] = []
    @Published var location = ""
    @Published var title = "Новая вкладка"
    @Published var progress: Double = 0
    @Published var back = false
    @Published var forward = false
    @Published var live = false
    @Published var loading = false
    @Published var javaScript = true
    @Published var blockThirdParty = false
    @Published var configuring = false
    @Published var includeCache = false
    @Published var outlineSite: String?
    @Published var outlineBusy = false
    @Published var outlineError: String?
    private var outlineContext: AnyObject?
    @Published var addonLabel: String?
    private var addonContext: AnyObject?
    private var addonDirectory: AddonDirectory?
    @Published var message: String?
    @Published var busy = false
    @Published var inspection: Inspection?
    private var requests: Task<Void, Never>?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if compiler(>=6.1)
        if #available(iOS 18.4, *) {
            let options = WKWebExtensionController.Configuration.nonPersistent()
            options.defaultWebsiteDataStore = config.websiteDataStore
            config.webExtensionController = WKWebExtensionController(configuration: options)
        }
        #endif
        let observer = Bundle.main.url(forResource: "Observe", withExtension: "js", subdirectory: "Tools")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let timing = WKUserScript(source: observer ?? "performance.setResourceTimingBufferSize(1500)",
                                  injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
        config.userContentController.addUserScript(timing)
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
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
        location = web.url?.absoluteString ?? ""
        title = web.title.flatMap { $0.isEmpty ? nil : $0 } ?? web.url?.host ?? "Новая вкладка"
        back = web.canGoBack
        forward = web.canGoForward
        loading = web.isLoading
        progress = web.estimatedProgress
    }

    func open(_ raw: String) {
        do {
            let url = try Documents.address(raw)
            location = url.absoluteString
            live = true
            web.load(URLRequest(url: url))
        } catch { message = error.localizedDescription }
    }

    func setBlocking(_ enabled: Bool) {
        let controller = web.configuration.userContentController
        if !enabled {
            controller.removeAllContentRuleLists()
            blockThirdParty = false
            if live { web.reload() }
            return
        }
        configuring = true
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["script"],"load-type":["third-party"]},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "Lens.ThirdParty",
                                                              encodedContentRuleList: rules) { [weak self] list, error in
            guard let self else { return }
            self.configuring = false
            guard let list else {
                self.message = error?.localizedDescription ?? "Не удалось создать правило."
                return
            }
            controller.add(list)
            self.blockThirdParty = true
            if self.live { self.web.reload() }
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
            return try Inspection(files: [file])
        }
    }

    func inspect() {
        loadReport { [web, world, includeCache] in
            guard let url = Bundle.main.url(forResource: "Capture", withExtension: "js"),
                  let page = web.url, page.scheme?.lowercased() == "https" else {
                throw LensError("Откройте страницу HTTPS и дождитесь её загрузки.")
            }
            let script = try String(contentsOf: url, encoding: .utf8)
            let result = try await web.callAsyncJavaScript(script, arguments: ["includeCache":includeCache],
                                                           in: nil, in: world)
            guard let json = result as? String, web.url == page else {
                throw LensError("Страница изменилась во время съёмки. Повторите проверку.")
            }
            return Inspection(json: json)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let main = navigationAction.targetFrame?.isMainFrame ?? true
        if main { preferences.allowsContentJavaScript = javaScript }
        guard let url = navigationAction.request.url, url.user == nil, url.password == nil,
              url.scheme?.lowercased() == "https" || (!main && ["about", "data", "blob"].contains(url.scheme ?? "")) else {
            if main { message = "Переход заблокирован. Разрешены только страницы HTTPS." }
            decisionHandler(.cancel, preferences)
            return
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel, preferences)
            if navigationAction.navigationType == .linkActivated { webView.load(navigationAction.request) }
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { message = error.localizedDescription }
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
        message = "WebKit завершил загрузку вкладки. Её можно обновить."
    }
}

struct BrowserSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
