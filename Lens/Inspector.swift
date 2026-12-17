import SwiftUI
import WebKit

private struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SharePanel: UIViewControllerRepresentable {
    let item: ShareFile

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent())
        }
        return vc
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// Only the bundled inspector gets this bridge. Remote tabs have no message handlers.
@MainActor
private final class InspectorModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var export: ShareFile?
    @Published var message: String?
    @Published var candidate: URL?
    @Published var busy = true
    let report: Inspection
    weak var web: WKWebView?
    let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Inspector")
    init(report: Inspection) { self.report = report }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "lens")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.navigationDelegate = self
        view.allowsLinkPreview = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web = view
        if let page {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            busy = false
            message = "Инспектор не собран. Выполните npm run build перед сборкой Xcode."
        }
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let allowed = navigationAction.targetFrame?.isMainFrame == true &&
            navigationAction.request.url?.standardizedFileURL == page?.standardizedFileURL
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView.url?.standardizedFileURL == page?.standardizedFileURL else { return }
        Task {
            defer { busy = false }
            do {
                _ = try await webView.callAsyncJavaScript(
                    "await window.begin(payload, section); return true;",
                    arguments: ["payload":report.json, "section":report.section], in: nil, in: .page)
            } catch { message = error.localizedDescription }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        busy = false
        message = error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        busy = false
        message = "WebKit остановил инспектор. Попробуйте меньший файл."
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let page,
              web?.url?.standardizedFileURL == page.standardizedFileURL,
              message.webView === web, let obj = message.body as? [String:String] else { return }
        do {
            switch obj["action"] {
            case "save":
                guard let content = obj["body"], let ext = obj["ext"] else { return }
                let data: Data
                if ext == "zip" {
                    guard let blob = Data(base64Encoded: content) else { throw LensError("Некорректный архив.") }
                    data = blob
                } else {
                    data = Data(content.utf8)
                }
                export = ShareFile(url: try Documents.output(data, extension: ext))
            case "request":
                guard !busy, let raw = obj["url"] else { return }
                candidate = try Documents.address(raw)
            case "copy":
                guard let content = obj["body"] else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text":content]],
                                             options: [.localOnly:true, .expirationDate:Date().addingTimeInterval(120)])
            default: break
            }
        } catch { self.message = error.localizedDescription }
    }

    func request(_ url: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let file = try await Documents.download(url)
                let json = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
                _ = try await web?.callAsyncJavaScript("await window.appendFile(payload); return true;",
                                                        arguments: ["payload":json], in: nil, in: .page)
            } catch { message = error.localizedDescription }
        }
    }
}

private struct LocalInspector: UIViewRepresentable {
    let model: InspectorModel
    func makeUIView(context: Context) -> WKWebView { model.makeWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "lens")
    }
}

struct InspectorScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: InspectorModel

    init(report: Inspection) {
        _model = StateObject(wrappedValue: InspectorModel(report: report))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Lens", systemImage: "viewfinder.circle.fill").font(.headline).foregroundStyle(Color.lens)
                Text("Инспектор").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Готово") { dismiss() }.font(.headline)
            }.padding(.horizontal).frame(height: 50)
            Divider()
            ZStack {
                LocalInspector(model: model)
                if model.busy { ProgressView().padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)) }
            }
        }
        .background(Color.coal)
        .sheet(item: $model.export) { SharePanel(item: $0) }
        .alert("Инспектор", isPresented: Binding(get: { model.message != nil },
                                                set: { if !$0 { model.message = nil } })) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(model.message ?? "") }
        .alert("Запросить ресурс повторно?", isPresented: Binding(get: { model.candidate != nil },
                                                                set: { if !$0 { model.candidate = nil } }),
               presenting: model.candidate) { url in
            Button("Запросить") { model.request(url) }
            Button("Отмена", role: .cancel) {}
        } message: { url in
            Text("Отдельный GET без cookies и параметров. Ответ может отличаться от оригинала.\n\n\(url.absoluteString)")
        }
    }
}
