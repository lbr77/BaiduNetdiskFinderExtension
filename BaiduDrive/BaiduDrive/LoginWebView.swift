import SwiftUI
import WebKit

struct LoginWebView: NSViewRepresentable {
    let onCookiesCaptured: (_ bduss: String, _ stoken: String, _ passStoken: String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookiesCaptured: onCookiesCaptured)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.startPolling(webView: webView)

        if let url = URL(string: "https://passport.baidu.com/v2/?login&u=https%3A%2F%2Fpan.baidu.com%2Fdisk%2Fmain") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onCookiesCaptured: (String, String, String?) -> Void
        private var timer: Timer?
        private var captured = false

        init(onCookiesCaptured: @escaping (String, String, String?) -> Void) {
            self.onCookiesCaptured = onCookiesCaptured
        }

        func startPolling(webView: WKWebView) {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self, weak webView] _ in
                guard let self, let webView, !self.captured else { return }
                self.checkCookies(in: webView)
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            checkCookies(in: webView)
        }

        private func checkCookies(in webView: WKWebView) {
            guard !captured else { return }
            let host = webView.url?.host ?? ""
            guard host.contains("pan.baidu.com") else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                var bduss: String?
                var panStoken: String?
                var fallbackStoken: String?
                var passStoken: String?
                for c in cookies where c.domain.contains("baidu.com") {
                    if c.name == "BDUSS" && !c.value.isEmpty { bduss = c.value }
                    if c.name == "STOKEN" && !c.value.isEmpty {
                        if c.domain.contains("pan.baidu.com") {
                            panStoken = c.value
                        } else {
                            fallbackStoken = c.value
                        }
                    }
                    if c.name == "PASS_STOKEN" && !c.value.isEmpty { passStoken = c.value }
                }
                if let bduss, let stoken = panStoken ?? fallbackStoken {
                    self.captured = true
                    DispatchQueue.main.async {
                        self.stop()
                        self.onCookiesCaptured(bduss, stoken, passStoken)
                    }
                }
            }
        }
    }
}

struct LoginSheetView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录百度网盘账号")
                    .font(.headline)
                Spacer()
                Button("取消") { dismiss() }
            }
            .padding()

            Divider()

            LoginWebView { bduss, stoken, passStoken in
                model.completeWebLogin(bduss: bduss, stoken: stoken, passStoken: passStoken)
            }
        }
        .frame(width: 520, height: 640)
    }
}
