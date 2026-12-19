import Foundation
import WebKit
import Combine
import UIKit

@MainActor
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var owner: BrowserSession?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

@MainActor
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published var pageURL: URL?
    @Published var isLoading = false
    @Published var note = ""
    @Published private(set) var waiting: [Candidate] = []
    @Published private(set) var failures: [Candidate] = []
    @Published private(set) var failureReasons: [String: String] = [:]
    @Published private(set) var active: Candidate?
    @Published var resolutionStage = ""
    @Published var resolutionFailed = false
    @Published var downloadName: String?
    @Published var received: Int64 = 0
    @Published var expected: Int64 = 0
    @Published var checking = false
    @Published var pendingCount = 0
    @Published var resultCount = 0
    @Published private(set) var safariCompatibility = false
    @Published private(set) var profileURL: URL?
    @Published private(set) var profileKind: ProfileKind = .unknown
    @Published private(set) var inspectingProfile = false
    @Published private(set) var awaitingProfileReturn = false
    @Published private(set) var diagnosticCount = 0
    @Published private(set) var chainState = ""
    @Published private(set) var webState = ""
    @Published private(set) var profileEvidence = ""
    @Published private(set) var profileRouteEvidence = ""
    @Published private(set) var profileEnrollmentChanged = false
    @Published private(set) var routeDiagnosis = ""
    @Published private(set) var profileHandoffCount = 0
    private var profileTask: Task<Void, Never>?
    private var profileToken = UUID()
    private var location = BrowserLocation()
    var distributionURL: URL? { location.recovery }
    var onRescan: (() -> Void)?
    var onLink: ((URL, String, URL?) -> Void)?
    var onPackage: ((SavedPackage) -> Void)?
    private(set) var webView: WKWebView!
    private let relay = MessageRelay()
    struct Checkpoint {
        let data: Data
        let file: URL
    }
    private var checkpoints: [String: Checkpoint] = [:]
    @Published private(set) var paused = Set<String>()
    @Published private(set) var pausing = false
    var canPause: Bool { !checking && !pausing && currentDownload != nil && destination != nil && received > 0 }
    func canResume(_ item: Candidate) -> Bool { checkpoints[item.id] != nil }
    private var currentDownload: WKDownload?
    private var progressObserver: NSKeyValueObservation?
    private var destination: URL?
    private var requestedDownload = false
    private var downloadToken = UUID()
    private var redirectCount = 0
    private var diagnosticLines: [String] = []
    private let diagnosticLimit = 800
    private var profileAttemptCount = 0
    private var lastProfileURLFingerprint: String?
    private var lastProfileBodyFingerprint: String?
    private var lastEnrollmentFingerprint: String?
    private var pageLoadToken = UUID()
    private var appInfoObserved = false
    private var observedSignType: String?
    private var observedDownloadType: String?
    private var observedMDMProfile = false
    private var observedWebPackage = false
    private var startupRecoveryCount = 0
    private let startupRecoveryLimit = 1
    private(set) var diagnosticExportURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("VelaIPA-diagnostic-\(UUID().uuidString).log")

    @Published var manifestCount = 0
    @Published var probeCount = 0
    let resolverCookies = URLSessionConfiguration.ephemeral.httpCookieStorage!
    private var origins: [String: WKWebView] = [:]

    override convenience init() { self.init(isolated: false) }
    init(isolated: Bool) {
        super.init()
        let controller = WKUserContentController()
        for name in ["LinkScanner", "BrowserProbe"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "js"),
               let script = try? String(contentsOf: url, encoding: .utf8) {
                controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
        }
        relay.owner = self
        controller.add(relay, name: "vela")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.websiteDataStore = isolated ? .nonPersistent() : .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        clearDiagnostics()
        logDiagnostic("session-start", url: nil, detail: "VelaIPA browser diagnostics; cookie values, request bodies and query values are not recorded")
    }
    nonisolated static func redactedDiagnosticURL(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "<invalid-url>" }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if let items = parts.queryItems, !items.isEmpty {
            parts.queryItems = items.map { URLQueryItem(name: $0.name, value: "<redacted>") }
        }
        let sensitive = CharacterSet.alphanumerics
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map { raw -> String in
            let decoded = String(raw).removingPercentEncoding ?? String(raw)
            let scalars = decoded.unicodeScalars.filter { sensitive.contains($0) }
            let hasLetter = scalars.contains { CharacterSet.letters.contains($0) }
            let hasNumber = scalars.contains { CharacterSet.decimalDigits.contains($0) }
            if decoded.count >= 12 && hasLetter && hasNumber { return "%3Credacted%3E" }
            return String(raw)
        }.joined(separator: "/")
        parts.percentEncodedPath = path
        return parts.string ?? "<invalid-url>"
    }
    func logDiagnostic(_ stage: String, url: URL?, detail: String = "") {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let safeURL = url.map(Self.redactedDiagnosticURL) ?? "-"
        let safeDetail = String(detail.replacingOccurrences(of: "\n", with: " ").prefix(240))
        diagnosticLines.append("[\(stamp)] \(String(stage.prefix(48))) \(safeURL)" + (safeDetail.isEmpty ? "" : " | \(safeDetail)"))
        if diagnosticLines.count > diagnosticLimit {
            diagnosticLines.removeFirst(100)
        } else if !diagnosticLines.isEmpty, let handle = try? FileHandle(forWritingTo: diagnosticExportURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(("\n" + diagnosticLines[diagnosticLines.count - 1]).utf8))
                diagnosticCount = diagnosticLines.count
                return
            } catch { /* Rebuild the file below after an interrupted append. */ }
        }
        diagnosticCount = diagnosticLines.count
        let header = [
            "VelaIPA diagnostic log",
            "Query values, cookies, authorization headers, request bodies and device identifiers are not recorded.",
            ""
        ]
        try? (header + diagnosticLines).joined(separator: "\n").write(to: diagnosticExportURL, atomically: true, encoding: .utf8)
    }
    func clearDiagnostics() {
        diagnosticLines.removeAll(keepingCapacity: true)
        diagnosticCount = 0
        chainState = ""
        webState = ""
        profileEvidence = ""
        profileRouteEvidence = ""
        profileEnrollmentChanged = false
        routeDiagnosis = ""
        profileAttemptCount = 0
        profileHandoffCount = 0
        lastProfileURLFingerprint = nil
        lastProfileBodyFingerprint = nil
        lastEnrollmentFingerprint = nil
        pageLoadToken = UUID()
        appInfoObserved = false
        observedSignType = nil
        observedDownloadType = nil
        observedMDMProfile = false
        observedWebPackage = false
        startupRecoveryCount = 0
        let header = "VelaIPA diagnostic log\nQuery values, cookies, authorization headers, request bodies and device identifiers are not recorded.\n"
        try? header.write(to: diagnosticExportURL, atomically: true, encoding: .utf8)
    }

    // Safari-style identification only; this does not add Safari's profile installation capabilities.
    static var safariUserAgent: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(v.majorVersion)_\(v.minorVersion)"
        let device = UIDevice.current.userInterfaceIdiom == .pad
            ? "iPad; CPU OS \(os) like Mac OS X" : "iPhone; CPU iPhone OS \(os) like Mac OS X"
        return "Mozilla/5.0 (\(device)) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(v.majorVersion).\(v.minorVersion) Mobile/15E148 Safari/604.1"
    }
    func setSafariCompatibility(_ enabled: Bool) {
        guard enabled != safariCompatibility, !downloading else { return }
        safariCompatibility = enabled
        webView.customUserAgent = enabled ? Self.safariUserAgent : nil
        startupRecoveryCount = 0
        if webView.url != nil {
            reloadCurrentPageFromOrigin(
                reason: enabled
                    ? "已启用 Safari 兼容，正在保留 Cookie/存储并从源站重新加载"
                    : "已恢复标准模式，正在保留 Cookie/存储并从源站重新加载"
            )
        } else {
            reloadDistribution()
            note = enabled ? "已启用 Safari 兼容，正在重新请求分发网页" : "已恢复标准模式，正在重新请求分发网页"
        }
    }
    var downloading: Bool { downloadName != nil || checking }
    func open(_ url: URL) {
        guard URLRules.webURL(url.absoluteString) != nil else { return }
        clearDiagnostics()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        logDiagnostic("open-entry", url: url, detail: "version=\(version) build=\(build)")
        location.begin(url)
        loadDistribution(url)
    }
    private func loadDistribution(_ url: URL) {
        profileTask?.cancel(); profileToken = UUID()
        profileURL = nil; profileKind = .unknown; inspectingProfile = false; awaitingProfileReturn = false
        pageLoadToken = UUID()
        appInfoObserved = false
        webView.stopLoading()
        pageURL = url; isLoading = true
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
    }
    func reloadCurrentPage() {
        startupRecoveryCount = 0
        reloadCurrentPageFromOrigin(reason: "正在从源站刷新当前网页；保留 Cookie、网页存储和当前会话")
    }
    private func reloadCurrentPageFromOrigin(reason: String) {
        guard !downloading, webView.url != nil else { return }
        pageLoadToken = UUID()
        appInfoObserved = false
        note = reason
        logDiagnostic("soft-reload-origin", url: webView.url ?? pageURL,
                      detail: "preserve-session=true cache=bypass")
        webView.reloadFromOrigin()
    }
    func reloadDistribution(fromEntry: Bool = false) {
        guard !downloading, let url = fromEntry ? location.entry : location.recovery else { return }
        if fromEntry { location.begin(url) }
        note = fromEntry ? "正在重新打开最初的分发页" : "正在重新加载分发网页"
        loadDistribution(url)
    }
    func prepareProfileHandoff() -> URL? {
        guard let url = profileURL, !downloading else { return nil }
        awaitingProfileReturn = true
        profileHandoffCount += 1
        logDiagnostic("profile-system-handoff", url: url,
                      detail: "attempt=\(profileAttemptCount) handoff=\(profileHandoffCount) kind=\(profileKind.rawValue)")
        note = "已把当前这一份描述文件交给 iOS。请在系统设置中确认安装，完成后返回 VelaIPA；当前网页会话不会重载。"
        return url
    }
    var profileFlowHint: String {
        switch profileKind {
        case .mdm:
            return "MDM 设备管理流程：系统安装后通常还要完成 MDM Check-In，网页才会继续。"
        case .deviceInformation:
            return "设备信息采集流程：传统超级签常见，系统安装后会向描述文件中的回调地址提交设备信息。"
        case .configuration:
            return "普通配置描述文件：它本身不代表 IPA 下载地址。"
        case .unknown:
            return "暂未确认描述文件类型；仍可把服务器原始文件交给 iOS 处理。"
        }
    }
    @discardableResult
    func continueAfterProfile() -> Bool {
        guard awaitingProfileReturn else { return false }
        guard !downloading, webView.url != nil else { return false }
        awaitingProfileReturn = false
        note = "已返回 VelaIPA，保持原分发会话继续等待网站状态"
        logDiagnostic("profile-return-resume", url: webView.url ?? pageURL,
                      detail: "preserve-session=true reload=false")
        rescanDOM()
        snapshotDiagnostics()
        return true
    }
    func copyCookiesForResolver() async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard !Task.isCancelled else { return }
        for old in resolverCookies.cookies ?? [] { resolverCookies.deleteCookie(old) }
        for cookie in cookies { resolverCookies.setCookie(cookie) }
    }
    func copyResolverCookiesToBrowser() async {
        for cookie in resolverCookies.cookies ?? [] {
            guard !Task.isCancelled else { return }
            await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        }
    }
    func rescanDOM() {
        webView.evaluateJavaScript("window.dispatchEvent(new Event('vela-rescan'))", completionHandler: nil)
    }
    func snapshotDiagnostics() {
        webView.evaluateJavaScript("window.dispatchEvent(new Event('vela-diagnostic-snapshot'))", completionHandler: nil)
    }
    fileprivate func receive(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: String] else { return }
        if body["event"] == "storage" {
            let details = [
                "cookieUDID=\(body["cookieUDID"] ?? "?")",
                "cookieUDIDV3=\(body["cookieUDIDV3"] ?? "?")",
                "localUDID=\(body["localUDID"] ?? "?")",
                "localUDIDV3=\(body["localUDIDV3"] ?? "?")",
                "queryUDID=\(body["queryUDID"] ?? "?")",
                "queryUDIDV3=\(body["queryUDIDV3"] ?? "?")"
            ].joined(separator: " ")
            webState = details
            logDiagnostic("web-state-\(body["reason"] ?? "snapshot")", url: pageURL, detail: details)
            return
        }
        if body["event"] == "semantic" {
            let route = body["endpoint"] ?? ""
            let endpoint = ["/api/app/AppDataInfo/", "/api/ipa/plistInfo/", "/api/device/install/query", "/api/device/mdm_download", "/api/device/install"].first { route == $0 || ($0.hasSuffix("/") && route.hasPrefix($0)) } ?? "api"
            if endpoint.contains("/api/app/AppDataInfo/") {
                appInfoObserved = true
            }
            let details = [
                body["code"].flatMap { $0.isEmpty ? nil : "code=\($0)" },
                body["dataStatus"].flatMap { $0.isEmpty ? nil : "data.status=\($0)" },
                body["signType"].flatMap { $0.isEmpty ? nil : "signType=\($0)" },
                body["downloadType"].flatMap { $0.isEmpty ? nil : "downloadType=\($0)" },
                body["repeat"].flatMap { $0.isEmpty ? nil : "repeat=\($0)" },
                "udidField=\(body["hasUDID"] ?? "?")",
                "mobileConfig=\(body["hasMobileConfig"] ?? "?")",
                "plist=\(body["hasPlist"] ?? "?")",
                "ipa=\(body["hasIPA"] ?? "?")"
            ].compactMap { $0 }.joined(separator: " ")
            chainState = "\(endpoint) · \(details)"
            updateRouteDiagnosis(endpoint: endpoint, body: body)
            let raw = body["url"] ?? ""
            logDiagnostic("api-state", url: raw.utf8.count <= 16384 ? URL(string: raw) : nil, detail: chainState)
            return
        }
        if body["event"] == "diagnostic" {
            let raw = body["url"] ?? ""
            let url = raw.utf8.count <= 16384 ? URL(string: raw) : nil
            let stage = body["stage"] ?? "web"
            let details = [
                body["method"].map { "method=\($0)" },
                body["status"].map { "status=\($0)" },
                body["contentType"].map { "type=\($0)" },
                body["contentLength"].map { "length=\($0)" }
            ].compactMap { $0 }.joined(separator: " ")
            if url?.path.contains("/api/app/AppDataInfo/") == true {
                if stage.contains("response") {
                    appInfoObserved = true
                } else if stage.contains("error") || stage.contains("timeout") || stage.contains("abort") {
                    appInfoObserved = true
                    chainState = "初始化接口 · \(stage) \(details)"
                    note = "分发页初始化接口失败。点右上刷新即可保留当前网页状态重试。"
                }
            }
            logDiagnostic(stage, url: url, detail: details)
            return
        }
        guard let raw = body["url"], raw.utf8.count <= 16384,
              let url = URL(string: raw), ["http", "https", "itms-services"].contains(url.scheme?.lowercased() ?? "") else { return }
        let source = String((body["source"] ?? "网页捕获").prefix(40))
        logDiagnostic("candidate-\(source)", url: url)
        onLink?(url, source, message.frameInfo.request.url ?? pageURL)
    }
    func updateRouteDiagnosis(endpoint: String, body: [String: String]) {
        if endpoint.contains("/api/app/AppDataInfo/") {
            if let value = body["signType"], !value.isEmpty { observedSignType = value }
            if let value = body["downloadType"], !value.isEmpty { observedDownloadType = value }
        }
        if body["hasPlist"] == "yes" || body["hasIPA"] == "yes" {
            observedWebPackage = true
            routeDiagnosis = "网页可见下载链：已经观察到 plist / IPA 入口。"
        }
        if endpoint == "/api/device/mdm_download", body["hasMobileConfig"] == "yes" {
            observedMDMProfile = true
            if observedSignType == "0", observedDownloadType == "2" {
                routeDiagnosis = "MDM 分发链：网页已下发设备管理描述文件；后续安装可能转入系统 MDM 命令通道。"
            } else {
                routeDiagnosis = "已观察到 MDM 描述文件下发。"
            }
        }
        guard endpoint == "/api/device/install/query", observedMDMProfile else { return }
        let status = body["dataStatus"] ?? ""
        let repeatCount = Int(body["repeat"] ?? "") ?? 0
        switch status {
        case "0":
            if repeatCount >= 29 {
                routeDiagnosis = "MDM enrollment 未确认：当前站点轮询已到上限，网页仍未收到设备注册完成状态。"
            }
        case "1":
            routeDiagnosis = "MDM 服务端已进入安装中状态；网页仍未暴露 plist / IPA。"
        case "2":
            routeDiagnosis = observedWebPackage
                ? "MDM 状态已成功，并且网页曾暴露 plist / IPA。"
                : "MDM 状态已成功，但网页未暴露 plist / IPA；下载地址若存在，可能只在系统 InstallApplication 命令通道。"
        case "4":
            routeDiagnosis = "MDM 服务端要求卸载或重新安装当前管理配置。"
        default:
            if !status.isEmpty {
                routeDiagnosis = "MDM 状态已结束，但网页没有提供可见的 plist / IPA 入口。"
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        logDiagnostic("navigation-start", url: webView.url ?? pageURL)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        pageURL = location.recovery ?? pageURL
        let token = pageLoadToken
        logDiagnostic("navigation-finish", url: webView.url ?? pageURL)
        snapshotDiagnostics()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, self.pageLoadToken == token, !self.appInfoObserved,
                  self.profileURL == nil, self.webView.url != nil else { return }
            if self.startupRecoveryCount < self.startupRecoveryLimit {
                self.startupRecoveryCount += 1
                self.chainState = "初始化接口 · 未响应，自动恢复 \(self.startupRecoveryCount)/\(self.startupRecoveryLimit)"
                self.note = "未观察到 AppDataInfo，VelaIPA 正在保留 Cookie/存储并从源站自动重载一次。"
                self.logDiagnostic("app-info-auto-recovery", url: self.webView.url ?? self.pageURL,
                                   detail: "attempt=\(self.startupRecoveryCount)/\(self.startupRecoveryLimit) preserve-session=true cache=bypass")
                self.reloadCurrentPageFromOrigin(reason: self.note)
                return
            }
            self.chainState = "初始化接口 · 自动恢复后仍未观察到 AppDataInfo 响应"
            self.note = "网页仍停在 loading…：自动恢复已用完。可点右上刷新再次从源站重试；“重新开始”会清掉当前调查会话。"
            self.logDiagnostic("app-info-watchdog-exhausted", url: self.webView.url ?? self.pageURL,
                               detail: "observed=false seconds=12 recovery=exhausted")
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        let ns = error as NSError
        logDiagnostic("navigation-provisional-fail", url: webView.url ?? pageURL, detail: "domain=\(ns.domain) code=\(ns.code)")
        if ns.code != NSURLErrorCancelled { note = "网页加载失败：\(error.localizedDescription)" }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        let ns = error as NSError
        logDiagnostic("navigation-fail", url: webView.url ?? pageURL, detail: "domain=\(ns.domain) code=\(ns.code)")
        if ns.code != NSURLErrorCancelled { note = "网页加载失败：\(error.localizedDescription)" }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoading = false
        logDiagnostic("web-content-terminated", url: webView.url ?? pageURL)
        note = "网页进程已退出，请重新加载页面"
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        logDiagnostic("navigation-action", url: url, detail: "method=\(action.request.httpMethod ?? "GET") main=\(action.targetFrame?.isMainFrame == true)")
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "itms-services" {
            onLink?(url, "安装按钮", action.sourceFrame.request.url ?? pageURL)
            note = "已捕获安装入口，请返回识别结果查看"
            decisionHandler(.cancel); return
        }
        if scheme == "about" { decisionHandler(.allow); return }
        guard URLRules.webURL(url.absoluteString) != nil else {
            note = "此入口需要外部应用处理"; decisionHandler(.cancel); return
        }
        if url.pathExtension.lowercased() == "mobileprovision" {
            note = "已保留分发网页；网站的安装辅助文件需要系统处理。"
            isLoading = false
            decisionHandler(.cancel); return
        }
        if ProfileInspector.isProfile(url: url) {
            captureProfile(url, canInspect: (action.request.httpMethod ?? "GET") == "GET")
            decisionHandler(.cancel); return
        }
        if action.shouldPerformDownload || url.pathExtension.lowercased() == "ipa" {
            onLink?(url, "下载按钮", action.sourceFrame.request.url ?? pageURL)
            note = "已捕获下载入口，请返回识别结果选择下载"
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let url = response.response.url {
            let filename = response.response.suggestedFilename ?? ""
            let mime = response.response.mimeType?.lowercased() ?? ""
            let status = (response.response as? HTTPURLResponse)?.statusCode ?? 0
            let length = response.response.expectedContentLength
            logDiagnostic("navigation-response", url: url,
                          detail: "status=\(status) type=\(mime) length=\(length) main=\(response.isForMainFrame)")
            if url.pathExtension.lowercased() == "mobileprovision" || filename.lowercased().hasSuffix(".mobileprovision") {
                note = "已保留分发网页；安装辅助文件不是 IPA。"
                isLoading = false
                decisionHandler(.cancel); return
            }
            if ProfileInspector.isProfile(url: url, filename: filename, mime: mime) {
                // The originating method/body may be unavailable here; do not replay the request.
                captureProfile(url, canInspect: false)
                decisionHandler(.cancel); return
            }
            if filename.lowercased().hasSuffix(".ipa") || ["application/octet-stream", "application/zip", "application/x-zip-compressed"].contains(mime) {
                onLink?(url, "下载响应", pageURL)
                note = "已发现安装包，请返回识别结果选择下载"
                decisionHandler(.cancel); return
            }
        }
        if let url = response.response.url {
            location.accept(url, mime: response.response.mimeType ?? "", mainFrame: response.isForMainFrame,
                            status: (response.response as? HTTPURLResponse)?.statusCode ?? 0)
            pageURL = location.recovery ?? pageURL
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func captureProfile(_ url: URL, canInspect: Bool) {
        guard URLRules.webURL(url.absoluteString) != nil else { return }
        profileTask?.cancel()
        let token = UUID(); profileToken = token
        profileAttemptCount += 1
        let urlFingerprint = ProfileInspector.fingerprint(Data(url.absoluteString.utf8))
        let urlRelation: String
        if let previous = lastProfileURLFingerprint {
            urlRelation = previous == urlFingerprint ? "same-url" : "changed-url"
        } else {
            urlRelation = "first-url"
        }
        lastProfileURLFingerprint = urlFingerprint
        profileEvidence = "attempt=\(profileAttemptCount) urlfp=\(urlFingerprint) \(urlRelation)"
        profileURL = url; profileKind = .unknown; inspectingProfile = canInspect; awaitingProfileReturn = true; isLoading = false
        logDiagnostic("profile-detected", url: url,
                      detail: "inspect=\(canInspect) attempt=\(profileAttemptCount) urlfp=\(urlFingerprint) relation=\(urlRelation)")
        note = "已发现描述文件入口；描述文件不是 IPA。可查看类型或在 Safari 中继续。"
        guard canInspect else { return }
        let referer = pageURL
        profileTask = Task { [weak self] in
            guard let self else { return }
            await self.copyCookiesForResolver()
            do {
                let page = try await BoundedFetch.get(url, referer: referer, cookies: self.resolverCookies)
                guard !Task.isCancelled, self.profileToken == token else { return }
                let analysis = ProfileInspector.analyze(page.data)
                self.profileKind = analysis.kind
                let bodyRelation: String
                if let previous = self.lastProfileBodyFingerprint {
                    bodyRelation = previous == analysis.fingerprint ? "same-body" : "changed-body"
                } else {
                    bodyRelation = "first-body"
                }
                self.lastProfileBodyFingerprint = analysis.fingerprint
                let enrollmentRelation: String
                if let current = analysis.enrollmentFingerprint {
                    if let previous = self.lastEnrollmentFingerprint {
                        enrollmentRelation = previous == current ? "same-enrollment" : "changed-enrollment"
                    } else {
                        enrollmentRelation = "first-enrollment"
                    }
                    self.lastEnrollmentFingerprint = current
                } else {
                    enrollmentRelation = "no-enrollment-fingerprint"
                }
                let cms = analysis.decodedCMS ? "yes" : "no"
                let checkIn = analysis.checkInHost ?? "-"
                let server = analysis.serverHost ?? "-"
                let profileService = analysis.profileServiceHost ?? "-"
                let enrollment = analysis.enrollmentFingerprint ?? "-"
                self.profileEvidence = "attempt=\(self.profileAttemptCount) cfgfp=\(analysis.fingerprint) \(bodyRelation) enrollfp=\(enrollment) \(enrollmentRelation) cms=\(cms)"
                self.profileRouteEvidence = "checkIn=\(checkIn) · server=\(server) · profileService=\(profileService)"
                self.profileEnrollmentChanged = enrollmentRelation == "changed-enrollment"
                self.logDiagnostic("profile-inspected", url: url,
                    detail: "kind=\(analysis.kind.rawValue) cfgfp=\(analysis.fingerprint) relation=\(bodyRelation) enrollfp=\(enrollment) enrollmentRelation=\(enrollmentRelation) bytes=\(analysis.bytes) cms=\(cms) checkInHost=\(checkIn) serverHost=\(server) profileServiceHost=\(profileService) topic=\(analysis.hasTopic ? "yes" : "no") identityCert=\(analysis.hasIdentityCertificateUUID ? "yes" : "no")")
                switch self.profileKind {
                case .mdm:
                    self.note = self.profileEnrollmentChanged
                        ? "网站已经生成新的 MDM enrollment；之前安装的描述文件可能不再对应当前这一轮。"
                        : "检测到 MDM：后续可能由系统接收安装命令，网页中不一定有 IPA 地址。"
                case .deviceInformation:
                    self.note = "检测到设备信息采集描述文件：这是传统超级签常见的 UDID 回调流程。"
                default:
                    self.note = "描述文件检查完成；此处仅显示文件分析结果，不代表本机安装状态。"
                }
            } catch {
                guard !Task.isCancelled, self.profileToken == token else { return }
                self.note = "描述文件类型未确认：可能需要网页会话，或文件无法读取。"
            }
            self.inspectingProfile = false
        }
    }

    func containsTask(_ candidate: Candidate) -> Bool {
        active?.id == candidate.id || waiting.contains { $0.id == candidate.id }
    }
    func discard(_ candidate: Candidate) {
        origins[candidate.id] = nil
        waiting.removeAll { $0.id == candidate.id }
        failures.removeAll { $0.id == candidate.id }
        failureReasons[candidate.id] = nil
        paused.remove(candidate.id)
        if let saved = checkpoints.removeValue(forKey: candidate.id) {
            try? FileManager.default.removeItem(at: saved.file)
        }
    }
    func start(_ candidate: Candidate, origin: BrowserSession? = nil) {
        guard !containsTask(candidate) else { return }
        let source = origin?.webView ?? origins[candidate.id] ?? self.webView!
        discard(candidate)
        origins[candidate.id] = source
        waiting.append(candidate)
        advance()
    }
    func resume(_ item: Candidate) {
        guard !containsTask(item), canResume(item) else { return }
        failures.removeAll { $0.id == item.id }
        failureReasons[item.id] = nil
        paused.remove(item.id)
        waiting.append(item)
        advance()
    }
    private func advance() {
        guard !downloading, active == nil, !waiting.isEmpty else { return }
        let candidate = waiting.removeFirst()
        active = candidate
        let webView = origins[candidate.id] ?? self.webView!
        note = ""; downloadName = candidate.name; received = 0; expected = 0; requestedDownload = true
        logDiagnostic("download-start", url: candidate.url, detail: "source=\(candidate.source)")
        downloadToken = UUID(); let token = downloadToken; redirectCount = 0
        if let saved = checkpoints.removeValue(forKey: candidate.id) {
            destination = saved.file
            logDiagnostic("download-resume", url: nil)
            webView.resumeDownload(fromResumeData: saved.data) { [weak self] download in
                self?.attach(download, token: token)
            }
            return
        }
        var request = URLRequest(url: candidate.url)
        request.setValue(URLRules.referer(candidate.referer, for: candidate.url), forHTTPHeaderField: "Referer")
        if let userAgent = webView.customUserAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        // WKDownload keeps the WKWebView cookie/session context, including HttpOnly cookies.
        webView.startDownload(using: request) { [weak self] download in
            self?.attach(download, token: token)
        }
    }
    private func attach(_ download: WKDownload, token: UUID) {
        guard self.requestedDownload, self.downloadToken == token else { download.cancel { _ in }; return }
        self.currentDownload = download
        download.delegate = self
        self.progressObserver = download.progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self] progress, _ in
            let done = progress.completedUnitCount, total = progress.totalUnitCount
            Task { @MainActor in
                guard let self, self.downloadToken == token, !self.pausing else { return }
                self.received = done; self.expected = total
            }
        }
    }
    func pauseDownload() {
        guard canPause, let download = currentDownload else { return }
        pausing = true
        let token = downloadToken
        currentDownload = nil
        progressObserver = nil
        download.cancel { [weak self] data in
            guard let self, self.downloadToken == token else { return }
            self.pausing = false
            self.hold(data, pausedByUser: true)
        }
    }
    private func hold(_ data: Data?, pausedByUser: Bool) {
        if let active {
            if pausedByUser { paused.insert(active.id) }
            let size = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            if let data, !data.isEmpty, let file = destination {
                checkpoints[active.id] = Checkpoint(data: data, file: file)
                destination = nil
                note = (pausedByUser ? "已暂停" : note) + " · 已接收 \(size)，可尝试续传"
            } else {
                note = (pausedByUser ? "已停止" : note) + " · 未获得断点，需从头下载"
            }
            logDiagnostic("download-held", url: nil, detail: "paused=\(pausedByUser) resumable=\(canResume(active))")
        }
        failTask()
    }
    func cancelDownload() {
        guard !checking, !pausing else { return }
        requestedDownload = false
        let partial = destination
        if let currentDownload {
            destination = nil
            self.currentDownload = nil
            currentDownload.cancel { _ in
                if let partial { try? FileManager.default.removeItem(at: partial) }
            }
        }
        note = "下载已取消"; cleanup()
    }
    private func failTask() {
        if let active {
            failureReasons[active.id] = note
            failures.insert(active, at: 0)
        }
        cleanup()
    }
    private func cleanup() {
        if let destination { try? FileManager.default.removeItem(at: destination) }
        destination = nil; currentDownload = nil; progressObserver = nil; downloadName = nil; requestedDownload = false
        downloadToken = UUID()
        if let active, !failures.contains(where: { $0.id == active.id }) { origins[active.id] = nil }
        active = nil
        advance()
    }
    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
        guard download === currentDownload else { decisionHandler(.cancel); return }
        redirectCount += 1
        logDiagnostic("download-redirect", url: request.url, detail: "status=\(response.statusCode) count=\(redirectCount)")
        guard redirectCount <= 10, let url = request.url,
              URLRules.webURL(url.absoluteString) != nil,
              !(response.url?.scheme == "https" && url.scheme != "https") else {
            decisionHandler(.cancel)
            if download === currentDownload { note = "下载跳转过多或连接发生降级，请重新识别"; failTask() }
            return
        }
        decisionHandler(.allow)
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard download === currentDownload else { completionHandler(nil); return }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            note = "下载失败：服务器没有返回有效文件，请重新识别链接"
            completionHandler(nil); failTask(); return
        }
        let type = http.mimeType?.lowercased() ?? ""
        logDiagnostic("download-response", url: http.url, detail: "status=\(http.statusCode) type=\(type) length=\(http.expectedContentLength)")
        guard !type.contains("text/html"), !type.contains("application/json") else {
            note = "服务器返回了网页或错误信息，链接可能已过期"
            completionHandler(nil); failTask(); return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        if let previous = destination { try? FileManager.default.removeItem(at: previous) }
        destination = url
        completionHandler(url)
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard download === currentDownload else { return }
        let ns = error as NSError
        logDiagnostic("download-fail", url: download.originalRequest?.url, detail: "domain=\(ns.domain) code=\(ns.code)")
        note = "下载失败：\(error.localizedDescription)"
        hold(resumeData, pausedByUser: false)
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard download === currentDownload, let file = destination else { return }
        checking = true; note = "正在检查安装包并计算 SHA-256…"
        Task {
            do {
                let package = try await Task.detached(priority: .utility) { try PackageStorage.inspectAndStore(file) }.value
                destination = nil
                logDiagnostic("download-finish", url: file, detail: "bytes=\(package.bytes) bundle=\(package.bundleID)")
                note = "已保存：\(package.name)"
                onPackage?(package)
            } catch {
                note = "文件检查失败：\(error.localizedDescription)"
                checking = false
                failTask()
                return
            }
            checking = false; cleanup()
        }
    }
}

