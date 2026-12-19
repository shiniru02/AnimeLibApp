import SwiftUI
import WebKit

/// Kodik's own web player, embedded in a small page on the site's address,
/// the same way the site does it. Its messages give the playback time, so
/// "Продолжить" works for Kodik too.
struct KodikView: UIViewRepresentable {
    let url: URL
    let model: PlayerModel

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loaded: URL?
        let model: PlayerModel
        var resumed = false

        init(model: PlayerModel) { self.model = model }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Keep ads and pop-ups out: only the player's own frames may navigate.
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false {
                return .cancel
            }
            return .allow
        }

        /// iOS took the page's memory while the app was away: it is made again
        /// and goes on from where it stood.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            log("Kodik: iOS выгрузила веб-плеер, открываю его снова с \(Timecode.display(model.kodikPosition))")
            model.kodikResume = model.kodikPosition
            resumed = false
            reload?()
        }

        var reload: (() -> Void)?

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let key = body["key"] as? String else { return }
            let value = (body["value"] as? NSNumber)?.doubleValue
                ?? ((body["value"] as? [String: Any])?["time"] as? NSNumber)?.doubleValue
            switch key {
            case "kodik_player_time_update":
                if let value { model.kodikTime(value) }
            case "kodik_player_duration_update":
                if let value {
                    model.kodikDuration(value)
                    resumeIfNeeded(message.webView)
                }
            case "kodik_player_video_ended":
                model.kodikEnded()
            default:
                break
            }
        }

        private func resumeIfNeeded(_ web: WKWebView?) {
            guard !resumed, let at = model.kodikResume, at > 10, let web else { return }
            resumed = true
            model.kodikResume = nil
            log("Kodik: продолжаю с \(Int(at)) с")
            web.evaluateJavaScript("kodikSeek(\(Int(at)))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // Off: when Kodik's video starts, iOS opens it in the system player,
        // the same one the AnimeLib player uses.
        cfg.allowsInlineMediaPlayback = false
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.userContentController.add(WeakMessageHandler(context.coordinator), name: "kodik")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.customUserAgent = Config.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        load(web, context)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.loaded != url { load(web, context) }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "kodik")
    }

    private func load(_ web: WKWebView, _ context: Context) {
        context.coordinator.loaded = url
        context.coordinator.resumed = false
        let src = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <meta name="referrer" content="origin">
        <style>html,body{margin:0;padding:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
        </head><body>
        <iframe id="k" src="\(src)" allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe>
        <script>
        window.addEventListener('message', function (e) {
          var d = e.data;
          if (typeof d === 'string') { try { d = JSON.parse(d); } catch (_) { return; } }
          if (d && typeof d.key === 'string' && d.key.indexOf('kodik_player') === 0) {
            window.webkit.messageHandlers.kodik.postMessage({ key: d.key, value: d.value === undefined ? null : d.value });
          }
        });
        function kodikSeek(s) {
          document.getElementById('k').contentWindow.postMessage({ key: 'kodik_player_api', value: { method: 'seek', seconds: s } }, '*');
        }
        </script></body></html>
        """
        let base = URL(string: Prefs.site + "/")
        web.loadHTMLString(html, baseURL: base)
        context.coordinator.reload = { [weak web] in web?.loadHTMLString(html, baseURL: base) }
    }
}

/// WKUserContentController keeps its handlers strongly; this breaks the cycle.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
