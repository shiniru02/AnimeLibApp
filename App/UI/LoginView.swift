import SwiftUI
import WebKit

/// The real lib.social login page. The password and the captcha stay on that page;
/// the app only catches the redirect with the one-time code.
struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pending = Auth.startLogin()
    @State private var exchanging = false
    @State private var error: String?
    @State private var pageLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                LoginWebView(url: pending.url, loading: $pageLoading) { callback in
                    handle(callback)
                }
                .opacity(exchanging ? 0.3 : 1)
                if exchanging || pageLoading {
                    ProgressView()
                }
            }
            .safeAreaInset(edge: .bottom) {
                Label("Приложение не видит вход в Safari. Google спросит пароль один раз, потом вход запоминается здесь.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
            }
            .navigationTitle("Вход в AnimeLib")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
            .alert("Не удалось войти", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("Ещё раз") { pending = Auth.startLogin() }
                Button("Закрыть", role: .cancel) { dismiss() }
            } message: {
                Text(error ?? "")
            }
        }
        .interactiveDismissDisabled(exchanging)
    }

    private func handle(_ callback: URL) {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let err = value("error") {
            error = value("error_description") ?? err
            return
        }
        guard value("state") == pending.state else {
            error = "Ответ сервера не совпал с запросом. Попробуйте ещё раз."
            return
        }
        guard let code = value("code") else {
            error = "Сервер не вернул код входа."
            return
        }
        exchanging = true
        Task {
            do {
                try await Auth.shared.finishLogin(code: code, pending: pending)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            exchanging = false
        }
    }
}

private struct LoginWebView: UIViewRepresentable {
    let url: URL
    @Binding var loading: Bool
    let onCallback: (URL) -> Void

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: LoginWebView
        var handled = false
        var loadedURL: URL?
        /// lib.social sometimes forgets which app asked for the sign-in after the
        /// password step ("Не удалось определить приложение"). Starting the request
        /// again then works, because the account is already signed in.
        var retries = 0

        init(_ parent: LoginWebView) { self.parent = parent }

        func start(_ web: WKWebView, _ url: URL) {
            loadedURL = url
            var req = URLRequest(url: url)
            req.setValue(Config.authReferer, forHTTPHeaderField: "Referer")
            web.load(req)
        }

        /// True when the URL is the OAuth callback; it is then handled once.
        func catchCallback(_ url: URL?) -> Bool {
            guard let url, url.absoluteString.hasPrefix(Config.redirectURI) else { return false }
            if !handled {
                handled = true
                let cb = url
                DispatchQueue.main.async { self.parent.onCallback(cb) }
            }
            return true
        }

        /// "Sign in with Google" may open a pop-up; show it in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil, let url = action.request.url {
                if !catchCallback(url) { webView.load(action.request) }
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            catchCallback(action.request.url) ? .cancel : .allow
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if catchCallback(webView.url) { webView.stopLoading() }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            log("Страница входа: \(webView.url?.host ?? "")\(webView.url?.path ?? "")")
            checkLostApp(webView)
        }

        private func checkLostApp(_ web: WKWebView) {
            guard !handled, retries < 2, let start = loadedURL else { return }
            Task {
                let result = try? await web.evaluateJavaScript("document.body ? String(document.body.innerText) : ''")
                guard !handled, let text = result as? String,
                      text.contains("Не удалось определить приложение") else { return }
                retries += 1
                log("lib.social не узнал приложение, повторяю запрос входа (\(retries))")
                self.start(web, start)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
            let failing = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
            if catchCallback(failing) { return }
            if (error as NSError).code != NSURLErrorCancelled {
                log("Страница входа не открылась: \(error.localizedDescription)")
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Keep Google and lib.social cookies between sign-ins.
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = Config.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.start(web, url)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedURL != url {
            context.coordinator.handled = false
            context.coordinator.retries = 0
            context.coordinator.start(web, url)
        }
    }
}
