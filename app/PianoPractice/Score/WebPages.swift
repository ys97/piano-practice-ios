import Combine
import Foundation
import UniformTypeIdentifiers
import WebKit
import os

/// Serves `Web/` from the bundle at `app://local/`: module scripts and workers do not load from file://.
final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "app"
    private let root = Bundle.main.resourceURL!.appending(path: "Web")

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let rel = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let file = root.appending(path: rel).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": "\(data.count)",
        ])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Receives the page's `window.Android` calls, posted through `webkit.messageHandlers.bridge`.
private final class Bridge: NSObject, WKScriptMessageHandler {
    let handle: @MainActor ([String: Any]) -> Void
    init(_ handle: @escaping @MainActor ([String: Any]) -> Void) { self.handle = handle }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated { handle(body) }
    }
}

@MainActor
private func makeWebView(shim: String, bridge: Bridge) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(BundleSchemeHandler(), forURLScheme: BundleSchemeHandler.scheme)
    config.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    config.userContentController.add(bridge, name: "bridge")
    let view = WKWebView(frame: .zero, configuration: config)
    view.isOpaque = false
    view.scrollView.contentInsetAdjustmentBehavior = .never
    return view
}

func jsString(_ s: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [s])
    let arr = String(decoding: data, as: UTF8.self)
    return String(arr.dropFirst().dropLast())
}

/// Owns the web view that renders the score with OpenSheetMusicDisplay (bundled, offline).
/// Calls before the page is ready are queued.
@MainActor
final class ScoreWeb {
    var onLoaded: (LoadedScore) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onMeasureTap: (Int) -> Void = { _ in }
    /// The zoom the page drew at: `zoom`, or less where a whole system would not fit the page's height.
    var onShownZoom: (Double) -> Void = { _ in }
    private(set) var zoom = 1.0
    private(set) var shownZoom = 1.0
    private var ready = false
    private var queue: [String] = []
    private let log = Logger(subsystem: "com.nimrc.piano", category: "ScoreWeb")
    let view: WKWebView

    // The page calls Android.pendingXml(), Android.zoom() and Android.titleShown() synchronously, so the
    // shim holds them.
    private static let shim = """
    window.Android = {
      _xml: "", _zoom: "1", _title: "1",
      pendingXml() { return this._xml; },
      zoom() { return this._zoom; },
      titleShown() { return this._title; },
      onReady() { webkit.messageHandlers.bridge.postMessage({ t: "ready" }); },
      onLoaded(json) { webkit.messageHandlers.bridge.postMessage({ t: "loaded", v: json }); },
      onError(msg) { webkit.messageHandlers.bridge.postMessage({ t: "error", v: String(msg) }); },
      onMeasureTap(m) { webkit.messageHandlers.bridge.postMessage({ t: "tap", v: m }); },
      onZoom(z) { webkit.messageHandlers.bridge.postMessage({ t: "zoom", v: Number(z) }); },
    };
    """

    init() {
        var handler: ((([String: Any]) -> Void))?
        view = makeWebView(shim: Self.shim, bridge: Bridge { handler?($0) })
        handler = { [weak self] in self?.receive($0) }
        view.load(URLRequest(url: URL(string: "\(BundleSchemeHandler.scheme)://local/score.html")!))
    }

    func load(_ xml: String) { js("Android._xml = \(jsString(xml)); loadScore()") }

    func gotoStep(_ i: Int) { js("gotoStep(\(i))") }

    func color(_ step: Int, _ midis: some Collection<Int>, _ color: String) {
        js("colorNotes(\(step), [\(midis.map(String.init).joined(separator: ","))], \(jsString(color)))")
    }

    func tag(_ step: Int, _ kind: String, _ text: String, midi: Int? = nil) {
        if let midi {
            js("tag(\(step), \(jsString(kind)), \(jsString(text)), \(midi))")
        } else {
            js("tag(\(step), \(jsString(kind)), \(jsString(text)))")
        }
    }

    func clearMarks() { js("clearMarks()") }

    func setTeacherVisible(_ visible: Bool) { js("setTeacherVisible(\(visible))") }

    /// Whether the score draws its title block (title, subtitle, composer). Off on a compact-height screen.
    func setTitleShown(_ shown: Bool) { js("Android._title = '\(shown ? 1 : 0)'; setTitleShown(\(shown))") }

    func setZoom(_ z: Double) {
        zoom = min(1.8, max(0.6, z))
        js("Android._zoom = '\(zoom)'; setZoom(\(zoom))")
    }

    /// Colours as `#RRGGBB`.
    func setTheme(paper: String, ink: String, cursor: String, cursorAlpha: Double, wrong: String, missed: String, tagBg: String) {
        view.backgroundColor = UIColor(hex: paper)
        let o: [String: Any] = ["paper": paper, "ink": ink, "cursor": cursor, "cursorAlpha": cursorAlpha, "wrong": wrong, "missed": missed, "tagBg": tagBg]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        js("setTheme(\(json))")
    }

    private func js(_ code: String) {
        if ready { view.evaluateJavaScript(code) } else { queue.append(code) }
    }

    private func receive(_ m: [String: Any]) {
        switch m["t"] as? String {
        case "ready":
            ready = true
            for c in queue { view.evaluateJavaScript(c) }
            queue.removeAll()
        case "loaded":
            do { onLoaded(try ScoreJSON.parse(m["v"] as? String ?? "")) } catch {
                log.error("score page's steps not read: \(error.localizedDescription, privacy: .public)")
                onError("这份乐谱读不出来。")
            }
        case "error":
            // OSMD's own message is for the log; the page says it in words.
            log.error("score page failed: \(m["v"] as? String ?? "", privacy: .public)")
            onError("这份乐谱读不出来。")
        case "tap": onMeasureTap((m["v"] as? NSNumber)?.intValue ?? 0)
        case "zoom":
            shownZoom = (m["v"] as? NSNumber)?.doubleValue ?? zoom
            onShownZoom(shownZoom)
        default: break
        }
    }
}

enum PlanState: CaseIterable { case idle, planning, ready, failed }

/// The robot hands seen from above (`Web/hands`): fingering and motion planned once per piece in
/// the page, then played in step with the demo. Calls before the page is ready are queued.
@MainActor
final class HandsWeb: ObservableObject {
    @Published private(set) var planState = PlanState.idle
    private var ready = false
    private var queue: [String] = []
    private var loadStarted: Int64 = 0
    private let log = Logger(subsystem: "com.nimrc.piano", category: "HandsWeb")
    let view: WKWebView

    private static let shim = """
    window.Android = {
      onReady() { webkit.messageHandlers.bridge.postMessage({ t: "ready" }); },
      onPlanned(ok, msg) { webkit.messageHandlers.bridge.postMessage({ t: "planned", ok: !!ok, v: String(msg) }); },
    };
    """

    init() {
        var handler: ((([String: Any]) -> Void))?
        view = makeWebView(shim: Self.shim, bridge: Bridge { handler?($0) })
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        handler = { [weak self] in self?.receive($0) }
        view.load(URLRequest(url: URL(string: "\(BundleSchemeHandler.scheme)://local/hands/index.html")!))
    }

    /// Plans `score` (teacher part left out) at `secPerWhole`, its target tempo.
    func load(_ score: Score, secPerWhole: Double) {
        planState = .planning
        loadStarted = HostClock.now()
        js("hands.load(\(jsString(handsPieceJSON(score, secPerWhole: secPerWhole))))")
    }

    /// Plays from `fromWhole` (whole notes from the start) at `msPerWhole`, heard at `startNanos` (host clock).
    func play(fromWhole: Double, msPerWhole: Double, startNanos: Int64) {
        let delayMs = Double(startNanos - HostClock.now()) / 1e6
        js("hands.play(\(fromWhole), \(msPerWhole), \(delayMs))")
    }

    func stop() { js("hands.stop()") }

    func seek(_ whole: Double) { js("hands.seek(\(whole))") }

    private func js(_ code: String) {
        if ready { view.evaluateJavaScript(code) } else { queue.append(code) }
    }

    private func receive(_ m: [String: Any]) {
        switch m["t"] as? String {
        case "ready":
            ready = true
            for c in queue { view.evaluateJavaScript(c) }
            queue.removeAll()
        case "planned":
            let ok = m["ok"] as? Bool ?? false
            let message = m["v"] as? String ?? ""
            // The page times itself from when it is ready; 指法规划中… shows from `load`.
            let seconds = Double(HostClock.now() - loadStarted) / 1e9
            if ok {
                log.info("hands \(message, privacy: .public), \(seconds, format: .fixed(precision: 1)) s after load")
            } else {
                log.warning("hands not planned: \(message, privacy: .public)")
            }
            planState = ok ? .ready : .failed
        default: break
        }
    }
}

extension UIColor {
    convenience init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
