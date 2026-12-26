import UIKit
import WebKit

final class MainViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let taktURL = URL(string: "https://car-coder-v3.asd123556656.workers.dev/")!
    private let bgDark = UIColor(red: 11/255, green: 13/255, blue: 16/255, alpha: 1)
    private let goldAccent = UIColor(red: 218/255, green: 175/255, blue: 70/255, alpha: 1)

    private var webView: WKWebView!
    private var bleBridge: BLEBridgeManager!

    private let splashOverlay = UIView()
    private let errorOverlay = UIView()
    private let errorMessageLabel = UILabel()

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = bgDark

        setupWebView()
        setupSplashOverlay()
        setupErrorOverlay()
        loadTakt()
    }

    private func loadBridgeScriptSource() -> String {
        if let url = Bundle.main.url(forResource: "takt_ble_bridge", withExtension: "js"),
           let src = try? String(contentsOf: url, encoding: .utf8) {
            return src
        }
        return ""
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let ucc = WKUserContentController()
        let bridgeSource = loadBridgeScriptSource()
        if !bridgeSource.isEmpty {
            let script = WKUserScript(source: bridgeSource, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            ucc.addUserScript(script)
        }
        config.userContentController = ucc

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = bgDark
        wv.scrollView.backgroundColor = bgDark
        wv.scrollView.bounces = false
        wv.allowsBackForwardNavigationGestures = false
        wv.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: view.topAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        self.webView = wv
        self.bleBridge = BLEBridgeManager(webView: wv, presenter: self)
        ucc.add(self.bleBridge, name: "taktBle")
    }

    private func setupSplashOverlay() {
        splashOverlay.backgroundColor = bgDark
        splashOverlay.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = "TAKT 車用診斷座艙"
        titleLbl.textColor = .white
        titleLbl.font = .systemFont(ofSize: 22, weight: .bold)

        let subLbl = UILabel()
        subLbl.text = "正在載入最新版本…"
        subLbl.textColor = UIColor(white: 0.65, alpha: 1)
        subLbl.font = .systemFont(ofSize: 14)

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = goldAccent
        spinner.startAnimating()

        stack.addArrangedSubview(titleLbl)
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(subLbl)

        splashOverlay.addSubview(stack)
        view.addSubview(splashOverlay)

        NSLayoutConstraint.activate([
            splashOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            splashOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splashOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splashOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: splashOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: splashOverlay.centerYAnchor),
        ])
    }

    private func setupErrorOverlay() {
        errorOverlay.backgroundColor = bgDark
        errorOverlay.isHidden = true
        errorOverlay.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = "無法連線到 TAKT 伺服器"
        titleLbl.textColor = .white
        titleLbl.font = .systemFont(ofSize: 20, weight: .bold)

        errorMessageLabel.text = "請確認手機網路已連線（Wi-Fi 或行動網路），再點下方按鈕重新載入。"
        errorMessageLabel.textColor = UIColor(white: 0.72, alpha: 1)
        errorMessageLabel.font = .systemFont(ofSize: 14)
        errorMessageLabel.textAlignment = .center
        errorMessageLabel.numberOfLines = 0

        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "重新整理"
        btnCfg.baseBackgroundColor = goldAccent
        btnCfg.baseForegroundColor = bgDark
        btnCfg.cornerStyle = .medium
        btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 32, bottom: 12, trailing: 32)
        let retryBtn = UIButton(configuration: btnCfg)
        retryBtn.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        stack.addArrangedSubview(titleLbl)
        stack.addArrangedSubview(errorMessageLabel)
        stack.addArrangedSubview(retryBtn)

        errorOverlay.addSubview(stack)
        view.addSubview(errorOverlay)

        NSLayoutConstraint.activate([
            errorOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            errorOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            errorOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            errorOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: errorOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: errorOverlay.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: errorOverlay.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: errorOverlay.trailingAnchor, constant: -28),
        ])
    }

    private func loadTakt() {
        errorOverlay.isHidden = true
        let req = URLRequest(url: taktURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20)
        webView.load(req)
    }

    @objc private func handleRetry() {
        splashOverlay.alpha = 1
        splashOverlay.isHidden = false
        loadTakt()
    }

    private func hideSplash() {
        guard !splashOverlay.isHidden else { return }
        UIView.animate(withDuration: 0.25, animations: {
            self.splashOverlay.alpha = 0
        }, completion: { _ in
            self.splashOverlay.isHidden = true
        })
    }

    private func showNetworkError(_ error: Error) {
        hideSplash()
        errorMessageLabel.text = "目前無法載入畫面，請確認手機網路連線正常後再試一次。\n（\(error.localizedDescription)）"
        errorOverlay.isHidden = false
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        errorOverlay.isHidden = true
        hideSplash()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        showNetworkError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        showNetworkError(error)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           navigationAction.targetFrame == nil {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: - WKUIDelegate (Traditional Chinese Alerts/Confirms)

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let ac = UIAlertController(title: "TAKT 提示", message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "確定", style: .default) { _ in completionHandler() })
        present(ac, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let ac = UIAlertController(title: "TAKT 確認", message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        ac.addAction(UIAlertAction(title: "確定", style: .default) { _ in completionHandler(true) })
        present(ac, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let ac = UIAlertController(title: "TAKT 輸入", message: prompt, preferredStyle: .alert)
        ac.addTextField { tf in tf.text = defaultText }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        ac.addAction(UIAlertAction(title: "確定", style: .default) { _ in
            completionHandler(ac.textFields?.first?.text)
        })
        present(ac, animated: true)
    }
}
