import SwiftUI
import WebKit
import Speech
import AVFoundation
import UserNotifications

// TradeScan3D Planner: the planner page, in its own app.
// Tasks live in Firebase (the TradeScan3D project), so the phone and the desktop page share one list.
let plannerURL = URL(string: "https://patryksuszko-spec.github.io/tradescan-planner/")!

@main
struct PlannerApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientationDelegate  // iPhone: opening screen upright, planner sideways
    var body: some Scene {
        WindowGroup { PlannerScreen() }
    }
}

struct PlannerScreen: View {
    @StateObject private var model = WebModel()
    @StateObject private var sub = Subscription()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            (model.dark ? Color(white: 0.12) : Color(red: 0.97, green: 0.97, blue: 0.98)).ignoresSafeArea()  // goes dark with the Keep awake dimming
            WebView(model: model)
            if model.mustPay, sub.active == false {
                SubscribeScreen(sub: sub, uid: model.uid,
                                openShared: model.hasShared ? { model.press("crewPlanBtn") } : nil,
                                signOut: { model.press("acctOut") },
                                deleteAccount: { model.deleting = true; model.press("delBtn") })
            }
            if model.failed {
                VStack(spacing: 14) {
                    Text("Can't reach Ganttalk").font(.title3.bold())
                    Text("Check your internet connection, then try again.").foregroundStyle(.secondary)
                    Button("Try again") { model.reload() }.buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.background, in: RoundedRectangle(cornerRadius: 18))
                .shadow(radius: 12)
            }
        }
        .onChange(of: phase) { _, p in if p == .active { Task { @MainActor in await sub.refresh(); model.handOver(sub.proofs) } } }   // a subscription that ended meanwhile; a hand-over that failed is tried again
        // hands each purchase to the planner page once someone is signed in, so the web page knows they pay
        .onChange(of: sub.proofs) { _, p in model.handOver(p) }
        .onChange(of: model.uid) { _, _ in model.handOver(sub.proofs) }
    }
}

final class WebModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var failed = false
    @Published var dark = false
    // who is signed in, as the planner page says (tellApp): only "owner" is asked to subscribe
    @Published private(set) var uid = ""
    @Published private var role = "none"
    @Published private(set) var hasShared = false   // someone shares a plan with them: that stays free to open
    @Published var deleting = false     // the page's own "Delete my account" window is open: the subscription screen steps aside
    var mustPay: Bool { role == "owner" && !uid.isEmpty && !deleting }
    func signedIn(_ uid: String, _ role: String, _ shared: Bool) { self.uid = uid; self.role = role; hasShared = shared; deleting = false }
    func press(_ id: String) { webView.evaluateJavaScript("document.getElementById('" + id + "')?.click()") }
    private var handedOver = Set<String>()   // account + record, so each is sent once per account
    private var sending = Set<String>()      // being handed over right now, so it isn't sent twice at once
    func handOver(_ proofs: [String]) {
        guard !uid.isEmpty else { return }
        for p in proofs where !handedOver.contains(uid + p) && !sending.contains(uid + p) {
            let key = uid + p
            sending.insert(key)
            // The record goes in as a plain string argument, never as part of the code. The page's ganttalkPurchase
            // asks the reader and answers true only once the reader has taken it; this waits for that answer.
            webView.callAsyncJavaScript(
                "if (typeof window.ganttalkPurchase !== 'function') return false; return (await window.ganttalkPurchase(jws)) === true;",
                arguments: ["jws": p], in: nil, in: .page
            ) { [weak self] result in
                guard let self = self else { return }
                self.sending.remove(key)
                if case .success(let got) = result, (got as? Bool) == true { self.handedOver.insert(key) }   // otherwise sent again next time
            }
        }
    }
    let webView: WKWebView
    private let dictation: Dictation
    private let reminders: DailyReminders
    private let printer: Printer

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // keeps you signed in between launches
        let d = Dictation()
        config.userContentController.add(d, name: "dictate")  // the planner's blue mic button talks to this
        let r = DailyReminders()
        config.userContentController.add(r, name: "reminders")  // the planner hands over each day's plan
        let pr = Printer()
        config.userContentController.add(pr, name: "print")  // the planner's Print today button
        let aw = Awake()
        config.userContentController.add(aw, name: "awake")  // Keep awake button on the opening screen
        let ac = AccountNews()
        config.userContentController.add(ac, name: "account")  // who is signed in, for the subscription
        config.userContentController.add(Orientation(), name: "orient")  // iPhone: upright for the big record button, sideways for the planner
        dictation = d
        reminders = r
        printer = pr
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        dictation.webView = webView
        printer.webView = webView
        ac.onChange = { [weak self] uid, role, shared in self?.signedIn(uid, role, shared) }
        aw.onDim = { [weak self] d in self?.dark = d }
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

    // Only the planner itself may fill this screen, because the page in it can use the microphone and print buttons.
    // Links to other sites (like Google) open in Safari instead; anything else that tries to take over the screen is stopped.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let frame = action.targetFrame, !frame.isMainFrame { decisionHandler(.allow); return }  // e.g. the robot check's own frame
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "https", url.host == plannerURL.host { decisionHandler(.allow); return }
        if action.navigationType == .linkActivated, ["https", "mailto", "tel"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }
}

// True only for messages from the planner page itself, not from anything framed inside it.
@MainActor func fromPlanner(_ message: WKScriptMessage) -> Bool {
    message.frameInfo.isMainFrame && message.frameInfo.securityOrigin.host == plannerURL.host
}

struct WebView: UIViewRepresentable {
    let model: WebModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// Hold-to-talk dictation for the planner's blue microphone button.
// The page sends "start" when the button is pressed and "stop" when it is let go;
// the words come back to the page as they are recognised.
final class Dictation: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private let recognizer = SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var holding = false

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message) else { return }
        guard let cmd = message.body as? String else { return }
        if cmd == "start" { start() } else { stop() }
    }

    private func js(_ fn: String, _ args: [Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let list = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.\(fn) && window.\(fn).apply(null, \(list))")
    }

    private func start() {
        holding = true
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.js("__dictErr", ["Speech recognition is off for this app. Turn it on in Settings, Ganttalk."]); return
                }
                AVAudioApplication.requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        if ok { self.begin() }
                        else { self.js("__dictErr", ["The microphone is off for this app. Turn it on in Settings, Ganttalk."]) }
                    }
                }
            }
        }
    }

    private func begin() {
        guard holding, task == nil else { return }
        guard let recognizer = recognizer, recognizer.isAvailable else {
            js("__dictErr", ["Dictation isn't available right now. Check your internet connection."]); return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch { js("__dictErr", ["Couldn't start the microphone."]); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        request = req
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in req.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch { cleanup(); js("__dictErr", ["Couldn't start the microphone."]); return }
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let result = result { self.js("__dictText", [result.bestTranscription.formattedString, result.isFinal]) }
                if error != nil || (result?.isFinal ?? false) { self.cleanup() }
            }
        }
        js("__dictOn", [])
    }

    private func stop() {
        holding = false
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()  // the last words still arrive, then cleanup runs
        if task == nil { js("__dictOff", []) }
    }

    private func cleanup() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        js("__dictOff", [])
    }
}

// Daily reminders. The planner sends the days ahead (time, title, task list);
// this schedules them as notifications on the device, replacing the previous set.
// Written as a plain bridge so the TradeScan3D app can reuse it as-is.
final class DailyReminders: NSObject, WKScriptMessageHandler {
    private struct Item: Decodable { let id: String; let at: Double; let title: String; let body: String }
    private struct Payload: Decodable { let items: [Item] }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message) else { return }
        guard let text = message.body as? String, let data = text.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        let center = UNUserNotificationCenter.current()
        let ours = { (ids: [String]) in ids.filter { $0.hasPrefix("ts3d-plan-") } }
        center.getPendingNotificationRequests { pending in
            center.removePendingNotificationRequests(withIdentifiers: ours(pending.map { $0.identifier }))
            guard !payload.items.isEmpty else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return }
                for item in payload.items.prefix(60) {
                    let content = UNMutableNotificationContent()
                    content.title = item.title
                    content.body = item.body
                    content.sound = .default
                    let date = Date(timeIntervalSince1970: item.at / 1000)
                    let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                    center.add(UNNotificationRequest(identifier: "ts3d-plan-" + item.id, content: content, trigger: trigger))
                }
            }
        }
    }
}

// Print today's list. The page hands over a one-page printable sheet; it is laid out in a hidden
// web view the size of a landscape page, then the iPhone/iPad print screen opens
// (AirPrint printer, or Save to Files as a PDF from its share button).
final class Printer: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var webView: WKWebView?
    private var sheet: WKWebView?
    private var title = "Today's list"
    private var landscape = true

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message) else { return }
        guard let text = message.body as? String, let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html = obj["html"] as? String else { return }
        title = (obj["title"] as? String) ?? "Today's list"
        landscape = obj["landscape"] as? Bool ?? true
        sheet?.removeFromSuperview()
        let plain = WKWebViewConfiguration()
        plain.defaultWebpagePreferences.allowsContentJavaScript = false  // a printed sheet never needs to run anything
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 720), configuration: plain)
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        v.navigationDelegate = self
        webView?.addSubview(v)
        sheet = v
        v.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ v: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, v === self.sheet else { return }
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .general
            info.jobName = self.title
            info.orientation = self.landscape ? .landscape : .portrait
            let formatter = v.viewPrintFormatter()
            formatter.perPageContentInsets = UIEdgeInsets(top: 36, left: 36, bottom: 36, right: 36)
            let pc = UIPrintInteractionController.shared
            pc.printInfo = info
            pc.printFormatter = formatter
            let done: UIPrintInteractionController.CompletionHandler = { [weak self] _, _, _ in
                self?.sheet?.removeFromSuperview(); self?.sheet = nil
            }
            if UIDevice.current.userInterfaceIdiom == .pad, let host = self.webView {
                pc.present(from: CGRect(x: 60, y: host.bounds.height - 60, width: 1, height: 1), in: host, animated: true, completionHandler: done)
            } else {
                pc.present(animated: true, completionHandler: done)
            }
        }
    }
}

// Keep awake: while the opening screen's button is on, the phone doesn't auto-lock. Off again when leaving that screen or the app.
final class Awake: NSObject, WKScriptMessageHandler {
    var onDim: ((Bool) -> Void)?
    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message) else { return }
        let m = message.body as? String ?? ""
        DispatchQueue.main.async {
            switch m {
            case "on": UIApplication.shared.isIdleTimerDisabled = true
            case "off": UIApplication.shared.isIdleTimerDisabled = false; self.onDim?(false)
            case "dim": self.onDim?(true)
            case "undim": self.onDim?(false)
            default: break
            }
        }
    }
}

// Who is signed in: the page sends {"uid": "...", "role": "none" | "free" | "owner", "crew": "yes" | "no"} whenever that changes.
final class AccountNews: NSObject, WKScriptMessageHandler {
    var onChange: ((String, String, Bool) -> Void)?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message), let text = message.body as? String, let data = text.data(using: .utf8),
              let j = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        onChange?(j["uid"] ?? "", j["role"] ?? "none", j["crew"] == "yes")
    }
}

// iPhone only: the opening screen with the big blue record button stands upright,
// and the planner itself turns sideways. The page says "launch" or "planner". The iPad turns freely.
final class OrientationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? Orientation.mask : .all
    }
}

final class Orientation: NSObject, WKScriptMessageHandler {
    static var mask: UIInterfaceOrientationMask = .portrait

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard fromPlanner(message), UIDevice.current.userInterfaceIdiom == .phone else { return }
        let m = message.body as? String ?? ""
        guard m == "launch" || m == "planner" else { return }
        Orientation.set(m == "launch" ? .portrait : .landscape)
    }

    @MainActor static func set(_ m: UIInterfaceOrientationMask) {
        guard mask != m else { return }
        mask = m
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            ws.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in }
        }
    }
}
