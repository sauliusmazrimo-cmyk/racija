import SwiftUI
import UIKit
import WebKit

let BASE_URL = URL(string: "https://racija-production.up.railway.app/")!

struct WebContainer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebVC { WebVC() }
    func updateUIViewController(_ vc: WebVC, context: Context) {}
}

/// Silpna nuoroda, kad WKUserContentController neišlaikytų valdiklio amžinai.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

final class WebVC: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private(set) var web: WKWebView!

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.applicationNameForUserAgent = "VoiceCH311iOS/\(Core.appVersion)"
        Self.keepForegroundPriority(cfg)

        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Shim.js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(WeakHandler(self), name: "n311")
        cfg.userContentController = ucc

        web = WKWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 11 / 255, green: 15 / 255, blue: 20 / 255, alpha: 1)
        web.scrollView.backgroundColor = web.backgroundColor
        web.scrollView.bounces = false
        web.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { web.isInspectable = true }
        view = web
        Core.shared.webView = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        web.load(URLRequest(url: BASE_URL))
    }

    /// Neoficialūs WebKit nustatymai, kad puslapis nebūtų užmigdomas fone.
    /// Jei šios iOS versijos WebKit jų neturi – tiesiog praleidžiami.
    private static func keepForegroundPriority(_ cfg: WKWebViewConfiguration) {
        for name in ["_setAlwaysRunsAtForegroundPriority:", "_setClientNavigationsRunAtForegroundPriority:"] {
            let sel = NSSelectorFromString(name)
            guard cfg.responds(to: sel), let imp = cfg.method(for: sel) else { continue }
            typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(imp, to: Fn.self)(cfg, sel, true)
            Core.shared.log("WebKit: \(name) įjungta")
        }
    }

    // MARK: - JS → native (asinchroniški kvietimai)
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any], let name = body["m"] as? String else { return }
        Core.shared.call(name, body["a"] as? [Any] ?? [])
    }

    // MARK: - sinchroniniai kvietimai per prompt(), kitaip – įprasti langai
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        if prompt == "__n311__" {
            var name = "", args: [Any] = []
            if let d = defaultText?.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                name = o["m"] as? String ?? ""
                args = o["a"] as? [Any] ?? []
            }
            completionHandler(Core.shared.sync(name, args))
            return
        }
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "Atšaukti", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "Gerai", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Gerai", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Ne", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "Taip", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }

    @available(iOS 15.0, *)
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.grant)
    }

    // MARK: - navigacija
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        let host = url.host ?? ""
        if url.scheme == "about" || url.scheme == "data" || host.isEmpty || host == BASE_URL.host {
            return decisionHandler(.allow)
        }
        if action.targetFrame?.isMainFrame ?? true {
            UIApplication.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showOffline()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Core.shared.log("WebKit procesas nutrūko – perkraunama")
        webView.load(URLRequest(url: BASE_URL))
    }

    private func showOffline() {
        let html = """
        <html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head>
        <body style='background:#0b0f14;color:#e6edf3;font-family:-apple-system,sans-serif;display:flex;flex-direction:column;
        align-items:center;justify-content:center;height:90vh;text-align:center'>
        <h2><span style='color:#ff8a1f'>311</span> VoiceCH</h2><p style='color:#7d8a99'>Nėra ryšio su serveriu</p>
        <button onclick="location.href='\(BASE_URL.absoluteString)'" style='padding:14px 28px;border:0;border-radius:12px;
        background:#ff8a1f;font-size:17px;font-weight:700'>Bandyti dar kartą</button></body></html>
        """
        web.loadHTMLString(html, baseURL: nil)
    }
}
