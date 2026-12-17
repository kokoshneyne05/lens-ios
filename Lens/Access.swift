import SwiftUI
import WebKit

struct OutsideLink {
    let url: URL
    let site: String
    let action: LinkAction

    var title: String {
        switch action {
        case .telegram: return "Открыть Telegram?"
        case .browser: return "Открыть ссылку вне Lens?"
        default: return "Передать ссылку приложению?"
        }
    }

    var description: String {
        if action == .telegram {
            let bot = TelegramLink.username(url).map { " → @" + $0 } ?? ""
            return site + bot + "\n\nПроверьте бота и запрашиваемые разрешения в Telegram. Затем вернитесь в Lens. Вкладка останется открытой."
        }
        let target = action == .browser ? (url.host ?? "") : url.absoluteString
        return site + " → " + target + "\n\nПриложение получит весь адрес, включая параметры."
    }
}

struct LinkNote: Identifiable {
    let id = UUID()
    let time = Date()
    let text: String
}

extension BrowserTab {
    func recordLink(_ text: String) {
        guard preferences.linkLog else { return }
        linkNotes.insert(LinkNote(text: text), at: 0)
        if linkNotes.count > 25 { linkNotes.removeLast() }
    }

    func offer(_ url: URL, action: LinkAction) {
        guard departure == nil else { return }
        let site = web.url?.host ?? "Lens"
        departure = OutsideLink(url: url, site: site, action: action)
        recordLink("Подтверждение · " + (action == .telegram ? (url.scheme == "tg" ? "tg" : "t.me") : "внешняя ссылка"))
    }

    func leave(_ link: OutsideLink) {
        Task { @MainActor in
            var opened: Bool
            if link.action == .telegram && TelegramLink.classify(link.url) == .universal {
                opened = await UIApplication.shared.open(link.url, options: [.universalLinksOnly: true])
                if !opened, let fallback = TelegramLink.appFallback(link.url) {
                    opened = await UIApplication.shared.open(fallback, options: [:])
                }
                if !opened {
                    recordLink("iOS не открыла приложение Telegram")
                    offer(link.url, action: .browser)
                    return
                }
            } else {
                opened = await UIApplication.shared.open(link.url, options: [:])
            }
            if opened {
                recordLink(link.action == .telegram ? "Ссылка передана Telegram" : "Ссылка передана iOS")
            } else {
                recordLink("iOS не нашла обработчик ссылки")
                message = "Не удалось открыть приложение. Проверьте, установлен ли Telegram или другой обработчик ссылки."
            }
        }
    }

    func trusted(_ frame: WKFrameInfo) -> Bool {
        if frame.isMainFrame { return true }
        let origin = frame.securityOrigin
        guard origin.protocol == "https", [0,443].contains(origin.port) else { return false }
        let host = origin.host.lowercased()
        return ["oauth.telegram.org", "t.me", "telegram.org"].contains(host) ||
            (web.url?.scheme == "https" && web.url?.host?.lowercased() == host && (web.url?.port ?? 443) == 443)
    }

    func login(_ configuration: WKWebViewConfiguration, popup: Bool, general: Bool = false) -> LoginWindow? {
        guard (general ? preferences.popups : preferences.telegram && preferences.telegramWindow),
              let site = web.url, Documents.webPage(site, allowHTTP: general && preferences.allowHTTP),
              loginWindow == nil else { return nil }
        let window = LoginWindow(configuration: configuration, site: site, popup: popup, general: general, owner: self)
        loginWindow = window
        recordLink(general ? "Открыто новое окно" : "Открыто окно входа")
        return window
    }

    func closeLogin() {
        loginWindow?.web.stopLoading()
        loginWindow = nil
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, trusted(navigationAction.sourceFrame),
              let url = navigationAction.request.url else { return nil }
        let kind = TelegramLink.classify(url)
        let click = navigationAction.navigationType == .linkActivated
        if kind == .app || kind == .universal {
            if preferences.telegram && (click || preferences.telegramRedirects) { offer(url, action: .telegram) }
            return nil
        }
        if kind == .oauth {
            guard click || preferences.telegramRedirects else { return nil }
            return login(configuration, popup: true)?.web
        }
        if url.absoluteString == "about:blank" {
            return login(configuration, popup: true, general: preferences.popups)?.web
        }
        if Documents.webPage(url, allowHTTP: preferences.allowHTTP) {
            if let previewURL, !Documents.sameOrigin(previewURL, url), preferences.navigation != .inside {
                if preferences.navigation == .browser { offer(url, action: .browser) }
                return nil
            }
            return login(configuration, popup: true, general: true)?.web
        }
        if preferences.externalLinks, let external = try? Documents.external(url.absoluteString) {
            offer(external, action: .normal)
        }
        return nil
    }
}

// Use WebKit's supplied configuration for window.open so window.opener/postMessage work.
// No inspector, page instrumentation, native script handler or user add-ons in this window.
@MainActor
final class LoginWindow: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    let site: URL
    let popup: Bool
    let general: Bool
    weak var owner: BrowserTab?
    @Published var host = "Ожидание перехода"
    @Published var problem: String?

    init(configuration: WKWebViewConfiguration, site: URL, popup: Bool, general: Bool, owner: BrowserTab) {
        self.owner = owner
        self.site = site
        self.popup = popup
        self.general = general
        configuration.userContentController = WKUserContentController()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = owner.javaScript
        #if compiler(>=6.1)
        if #available(iOS 18.4, *) { configuration.webExtensionController = nil }
        #endif
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
    }

    private func permits(_ url: URL) -> Bool {
        guard let owner else { return false }
        if !general { return TelegramLink.permitsWindow(url, site: site) }
        guard Documents.webPage(url, allowHTTP: owner.preferences.allowHTTP) else { return false }
        if TelegramLink.classify(url) == .oauth { return owner.preferences.telegram && owner.preferences.telegramWindow }
        return owner.previewURL == nil || owner.preferences.navigation == .inside || Documents.sameOrigin(site, url)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if owner?.loginWindow === self { owner?.closeLogin() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let owner, owner.loginWindow === self, let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        let kind = TelegramLink.classify(url)
        if (kind == .app || kind == .universal), owner.trusted(action.sourceFrame),
           owner.preferences.telegram && (action.navigationType == .linkActivated || owner.preferences.telegramRedirects) {
            decisionHandler(.cancel)
            if host == "Ожидание перехода" { owner.closeLogin() }
            owner.offer(url, action: .telegram)
            return
        }
        if general && action.shouldPerformDownload && owner.preferences.downloads &&
            GameFiles.canDownload(url, allowHTTP: owner.preferences.allowHTTP) {
            decisionHandler(.download)
            return
        }
        if general && kind == nil && owner.preferences.externalLinks && action.sourceFrame.isMainFrame,
           let external = try? Documents.external(url.absoluteString) {
            decisionHandler(.cancel)
            owner.offer(external, action: .normal)
            return
        }
        guard permits(url) else {
            decisionHandler(.cancel)
            if action.targetFrame?.isMainFrame != false { problem = "Сторонний переход в окне входа остановлен." }
            return
        }
        if !popup, action.targetFrame?.isMainFrame == true, Documents.sameOrigin(site, url) {
            decisionHandler(.cancel)
            owner.closeLogin()
            owner.web.load(action.request)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if general, let owner, owner.preferences.downloads, response.isForMainFrame,
           let url = response.response.url, permits(url) {
            let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
            if !response.canShowMIMEType || disposition?.lowercased().hasPrefix("attachment") == true {
                decisionHandler(.download)
                return
            }
        }
        let permitted = response.response.url.map {
            $0.absoluteString == "about:blank" || permits($0)
        } ?? false
        decisionHandler(permitted ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        if let owner { GameLibrary.shared.track(download, tab: owner) }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        if let owner { GameLibrary.shared.track(download, tab: owner) }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host ?? "Ожидание перехода"
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { problem = "Окно входа не загрузилось." }
    }
}

struct LoginSurface: View {
    @ObservedObject var login: LoginWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(login.general ? "Новое окно" : "Окно входа").foregroundStyle(.secondary).font(.caption)
                    Text(login.host).font(.headline).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Закрыть") { login.owner?.closeLogin() }
            }.padding()
            if let error = login.problem { Text(error).font(.footnote).foregroundStyle(.orange).padding() }
            BrowserSurface(web: login.web)
        }.background(Color.coal)
    }
}
