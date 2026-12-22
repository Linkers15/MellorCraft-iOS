import UIKit
import WebKit

/// Full-screen host for the game page. The page draws and runs game rules; everything it asks for
/// under /native/ is answered by the Swift engine.
final class GameViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {
    private static let start = URL(string: "\(GameSchemeHandler.scheme)://localhost/index.html")!

    private let store: KeyValueStore
    private let router: Router
    private let schemeHandler: GameSchemeHandler
    private var webView: WKWebView!

    init() {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
        // Creating this folder makes it visible in the Files app, ready for the player's tracks.
        let music = documents.appendingPathComponent("Music", isDirectory: true)
        try? files.createDirectory(at: music, withIntermediateDirectories: true)
        store = KeyValueStore(folder: support.appendingPathComponent("Storage", isDirectory: true))
        router = Router(engine: NativeEngine(), store: store)
        schemeHandler = GameSchemeHandler(router: router, folders: [Bundle.main.bundleURL.appendingPathComponent("Web", isDirectory: true), music])
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let info = ProcessInfo.processInfo
        let memory = Double(info.physicalMemory) / 1_073_741_824
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: GameSchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.userContentController.addUserScript(WKUserScript(
            source: "window.__MELLOR_NATIVE__={cores:\(info.activeProcessorCount),memoryGB:\(memory)};",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(self, name: "mellorStorage")

        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.allowsLinkPreview = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif
        view.addSubview(webView)

        router.onExport = { [weak self] name, data in DispatchQueue.main.async { self?.share(name, data) } }
        webView.load(URLRequest(url: GameViewController.start))
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    /// The first swipe from an edge belongs to the game, not to Control Centre or the app switcher.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    func saveWorld(completion: @escaping () -> Void) {
        guard let webView = webView else { completion(); return }
        webView.evaluateJavaScript("try{saveSingleplayerWorld(true)}catch(e){};0") { [store] _, _ in
            DispatchQueue.global(qos: .userInitiated).async {
                store.flush()
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    // MARK: Storage writes

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let key = body["key"] as? String else { return }
        store.set(key, body["value"] as? String)
    }

    // MARK: Exports

    private func share(_ name: String, _ data: Data) {
        let safe = name.replacingOccurrences(of: "/", with: "_")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "MellorCraft.json" : safe)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }

    // MARK: Recovery

    /// iOS may kill the page under memory pressure; the world was autosaved, so start again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.load(URLRequest(url: GameViewController.start)) }
}
