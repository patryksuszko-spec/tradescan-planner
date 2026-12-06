import SwiftUI
import WebKit

// TradeScan3D Planner: the planner page, in its own app.
// Tasks live in Firebase (the TradeScan3D project), so the phone and the desktop page share one list.
let plannerURL = URL(string: "https://patryksuszko-spec.github.io/tradescan-planner/")!

@main
struct PlannerApp: App {
    var body: some Scene {
        WindowGroup { PlannerScreen() }
    }
}

struct PlannerScreen: View {
    @StateObject private var model = WebModel()
    var body: some View {
        ZStack {
            Color(red: 0.97, green: 0.97, blue: 0.98).ignoresSafeArea()
            WebView(model: model)
            if model.failed {
                VStack(spacing: 14) {
                    Text("Can't reach the planner").font(.title3.bold())
                    Text("Check your internet connection, then try again.").foregroundStyle(.secondary)
                    Button("Try again") { model.reload() }.buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.background, in: RoundedRectangle(cornerRadius: 18))
                .shadow(radius: 12)
            }
        }
    }
}

final class WebModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var failed = false
    let webView: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // keeps you signed in between launches
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pulled(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        webView.load(URLRequest(url: plannerURL, cachePolicy: .reloadRevalidatingCacheData))
    }

    @objc private func pulled(_ sender: UIRefreshControl) {
        reload()
        sender.endRefreshing()
    }

    func reload() {
        failed = false
        if webView.url == nil { webView.load(URLRequest(url: plannerURL)) } else { webView.reload() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { failed = false }

    // Links to other sites (like Google) open in Safari instead of inside the app.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, action.navigationType == .linkActivated, url.host != plannerURL.host {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

struct WebView: UIViewRepresentable {
    let model: WebModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
