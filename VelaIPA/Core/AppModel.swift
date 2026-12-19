import Foundation
import Combine
import WebKit

@MainActor
private final class ResolutionBudget {
    var visited = Set<String>()
}

@MainActor
final class AppModel: ObservableObject {
    @Published var input = ""
    @Published var candidates: [Candidate] = []
    @Published var testFlightInvite: TestFlightInvite?
    @Published var packages: [SavedPackage] = []
    @Published var status = "粘贴分发页或安装链接，开始识别"
    @Published var busy = false
    @Published var showBrowser = false
    @Published var selectedTab = 0
    let browser: BrowserSession
    private let parser = LinkParser()
    private let fetch: (URL, URL?) async throws -> FetchedPage
    private let probePackage: (URL, URL?) async throws -> Int64?
    private let importCookies: (BrowserSession) async -> Void
    private let exportCookies: (BrowserSession) async -> Void
    private var generation = UUID()
    private var browserEntryURL: URL?
    private var worker: Task<Void, Never>?
    private struct PendingLink {
        let url: URL
        let source: String
        let referer: URL?
    }
    private var pending: [PendingLink] = []
    private var pendingIDs = Set<String>()

    init(fetch: ((URL, URL?) async throws -> FetchedPage)? = nil,
         probePackage: ((URL, URL?) async throws -> Int64?)? = nil,
         importCookies: @escaping (BrowserSession) async -> Void = { await $0.copyCookiesForResolver() },
         exportCookies: @escaping (BrowserSession) async -> Void = { await $0.copyResolverCookiesToBrowser() },
         isolated: Bool = false) {
        let browser = BrowserSession(isolated: isolated)
        self.browser = browser
        let jar = browser.resolverCookies
        self.fetch = fetch ?? { try await BoundedFetch.get($0, referer: $1, cookies: jar) }
        self.probePackage = probePackage ?? { try await BoundedFetch.probePackage($0, referer: $1, cookies: jar) }
        self.importCookies = importCookies
        self.exportCookies = exportCookies
        if !isolated { packages = PackageStorage.load() }
        browser.onLink = { [weak self] url, source, referer in self?.receive(url, source: source, referer: referer) }
        browser.onRescan = { [weak self] in self?.rescanPage() }
        browser.onPackage = { [weak self] package in
            self?.archive(package)
        }
    }
    @Published var libraryMessage = ""
    @Published var importing = false
    @Published private(set) var repairing = false
    func repairLibrary() {
        guard !repairing else { return }
        repairing = true
        libraryMessage = "正在检查资料库中的 IPA…"
        let known = Set(packages.map(\.filename))
        Task {
            defer { repairing = false }
            do {
                let (found, skipped) = try await Task.detached(priority: .utility) {
                    try PackageStorage.recover(excluding: known)
                }.value
                let current = Set(packages.map(\.filename))
                let additions = found.filter { !current.contains($0.filename) && PackageStorage.isPackageFile($0.url) }
                let merged = packages + additions
                try PackageStorage.save(merged)
                packages = merged
                libraryMessage = "恢复 \(additions.count) 个安装包，跳过 \(skipped) 个无效文件"
            } catch { libraryMessage = "恢复失败：" + error.localizedDescription }
        }
    }
    func archive(_ package: SavedPackage) {
        if let existing = packages.first(where: { $0.sha256 == package.sha256 && FileManager.default.fileExists(atPath: $0.url.path) }) {
            if existing.url != package.url { try? FileManager.default.removeItem(at: package.url) }
            libraryMessage = "已有相同文件：" + existing.name
            browser.note = libraryMessage
            return
        }
        packages.insert(package, at: 0)
        do {
            try PackageStorage.save(packages)
            libraryMessage = "已保存：" + package.name
        } catch {
            libraryMessage = "文件已保存，但索引写入失败"
            browser.note = libraryMessage
        }
    }
    func bringIn(_ input: URL) {
        guard input.pathExtension.lowercased() == "ipa" else { libraryMessage = "请选择 .ipa 文件"; return }
        guard !importing else { return }
        importing = true
        libraryMessage = "正在检查安装包…"
        Task {
            defer { importing = false }
            do {
                let package = try await Task.detached(priority: .utility) {
                    let granted = input.startAccessingSecurityScopedResource()
                    defer { if granted { input.stopAccessingSecurityScopedResource() } }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: copy) }
                    try FileManager.default.copyItem(at: input, to: copy)
                    return try PackageStorage.inspectAndStore(copy)
                }.value
                archive(package)
            } catch { libraryMessage = error.localizedDescription }
        }
    }
    private func reset(clearResults: Bool) {
        generation = UUID()
        worker?.cancel(); worker = nil
        pending = []; pendingIDs = []; busy = false
        browser.pendingCount = 0
        browser.resolutionStage = ""
        browser.resolutionFailed = false
        if clearResults {
            candidates = []
            testFlightInvite = nil
            browser.resultCount = 0
        }
    }
    func cancelAnalysis() {
        reset(clearResults: false)
        status = "识别已取消，已有结果保留"
    }
    func analyze() {
        guard let url = URLRules.input(input) else { status = "请输入完整网页地址或安装链接"; return }
        reset(clearResults: true)
        enqueue(url, source: "粘贴链接", referer: nil)
    }
    func openBrowser() {
        guard let url = URLRules.input(input) else { status = "请先填写分发页地址"; return }
        guard URLRules.webURL(url.absoluteString) != nil else { status = "安装清单可直接识别；网页模式需要分发页网址"; return }
        if browser.pageURL == nil || browserEntryURL != url {
            reset(clearResults: true)
            browser.open(url); browserEntryURL = url
        }
        showBrowser = true
    }
    func rescanPage() {
        if busy {
            browser.note = "正在解析安装入口，请等待当前识别完成"
            browser.logDiagnostic("rescan-deferred", url: nil, detail: "busy=true")
            return
        }
        guard let url = browser.webView.url, URLRules.webURL(url.absoluteString) != nil else { return }
        reset(clearResults: true)
        input = url.absoluteString; browserEntryURL = url
        browser.rescanDOM()
        enqueue(url, source: "重新识别网页", referer: url)
    }
    private func add(_ candidate: Candidate, token: UUID) {
        guard token == generation else { return }
        if let index = candidates.firstIndex(where: { $0.id == candidate.id }) {
            let current = candidates[index]
            if current.verifiedBytes == nil && candidate.verifiedBytes != nil {
                candidates[index] = candidate
            } else if current.title == nil && candidate.title != nil {
                candidates[index] = candidate
            }
        } else if candidates.count < 128 { candidates.append(candidate) }
        browser.resultCount = candidates.count + (testFlightInvite == nil ? 0 : 1)
    }
    private func receive(_ url: URL, source: String, referer: URL?) {
        enqueue(url, source: source, referer: referer)
    }
    private func requestKey(_ url: URL) -> String {
        (URLRules.manifestURL(url) ?? url).absoluteString
    }
    private func enqueue(_ url: URL, source: String, referer: URL?) {
        let key = requestKey(url)
        guard !pendingIDs.contains(key) else {
            browser.logDiagnostic("resolver-coalesced", url: nil)
            return
        }
        guard pending.count < 64 else {
            status = "网页入口较多，部分入口未入队；处理完成后可重新识别当前页"
            browser.note = status
            return
        }
        pendingIDs.insert(key)
        pending.append(PendingLink(url: url, source: source, referer: referer))
        browser.pendingCount = pending.count + (worker == nil ? 0 : 1)
        guard worker == nil else { return }
        browser.resolutionFailed = false
        verifiedSizes.removeAll()
        browser.manifestCount = 0
        browser.probeCount = 0
        browser.resolutionStage = "正在准备识别"
        busy = true
        let token = generation
        worker = Task {
            var lastError: Error?
            while token == generation, !Task.isCancelled, !pending.isEmpty {
                let next = pending.removeFirst()
                browser.pendingCount = pending.count + 1
                status = "正在识别入口，还剩 \(pending.count) 项…"
                browser.logDiagnostic("resolver-start", url: nil, detail: "install=\(next.url.scheme?.lowercased() == "itms-services") pending=\(pending.count)")
                await importCookies(browser)
                guard token == generation, !Task.isCancelled else { return }
                do {
                    try await resolve(next.url, source: next.source, referer: next.referer, depth: 0, token: token, budget: ResolutionBudget())
                } catch {
                    if Task.isCancelled || token != generation { return }
                    let reason = (error as? VelaError)?.errorDescription ?? "network code=\((error as NSError).code)"
                    browser.logDiagnostic("resolver-failed", url: nil, detail: reason)
                    let stage = browser.resolutionStage
                    lastError = VelaError.message("\(stage) · \(Self.explain(error))")
                }
                guard token == generation else { return }
                pendingIDs.remove(requestKey(next.url))
            }
            guard token == generation else { return }
            browser.logDiagnostic("resolver-finished", url: nil, detail: "results=\(candidates.count) errors=\(lastError != nil)")
            verifiedSizes.removeAll()
            worker = nil; busy = false; browser.pendingCount = 0
            if let invite = testFlightInvite {
                status = "TestFlight · \(invite.displayName) · \(invite.state.label)"
            } else if candidates.isEmpty {
                status = lastError.map { "识别未完成：\($0.localizedDescription)" }
                    ?? "暂未发现安装包。打开网页操作，或在签名完成后重新识别当前页。"
            } else {
                status = "发现 \(candidates.count) 个候选安装包" + (lastError == nil ? "，下载后将检查文件结构" : "；部分入口解析失败，可重新识别")
            }
            browser.resolutionFailed = candidates.isEmpty && testFlightInvite == nil && lastError != nil
            browser.resolutionStage = ""
            browser.note = status
        }
    }
    private static func explain(_ error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "请求超时，请检查网络后重试"
            case .notConnectedToInternet, .networkConnectionLost: return "网络已断开，恢复连接后重试"
            case .cannotFindHost, .dnsLookupFailed: return "域名解析失败，请检查网址或网络"
            default: break
            }
        }
        return error.localizedDescription
    }
    private var verifiedSizes: [[String]: Int64] = [:]
    private func verify(_ url: URL, _ referer: URL?) async throws -> Int64? {
        let key = [url.absoluteString, referer?.absoluteString ?? ""]
        if let cached = verifiedSizes[key] {
            browser.logDiagnostic("probe-reused", url: nil)
            return cached < 0 ? nil : cached
        }
        browser.probeCount += 1
        let size = try await probePackage(url, referer)
        try Task.checkCancellation()
        verifiedSizes[key] = size ?? -1
        return size
    }
    private func resolve(_ original: URL, source: String, referer: URL?, depth: Int, token: UUID, budget: ResolutionBudget) async throws {
        try Task.checkCancellation()
        guard token == generation, depth <= 3 else { return }
        if original.host?.lowercased() == "testflight.apple.com" {
            guard TestFlightInspector.code(from: original) != nil else {
                throw VelaError.message("TestFlight 链接缺少有效的 join code")
            }
            let page = try await fetch(original, referer)
            try Task.checkCancellation()
            guard token == generation else { return }
            guard let invite = TestFlightInspector.parse(page.data, url: page.url) else {
                throw VelaError.message("TestFlight 页面已响应，但没有识别到有效公开邀请")
            }
            testFlightInvite = invite
            browser.resultCount = candidates.count + 1
            return
        }
        let url: URL
        if original.scheme?.lowercased() == "itms-services" {
            guard let manifest = URLRules.manifestURL(original) else { throw VelaError.message("安装链接缺少有效的清单地址") }
            url = manifest
        } else {
            guard let web = URLRules.webURL(original.absoluteString) else { return }
            url = web
        }
        browser.resolutionStage = url.pathExtension.lowercased() == "ipa" ? "正在检查 IPA 文件头" : "正在读取网页或安装清单"
        browser.logDiagnostic("resolver-target", url: nil, detail: "depth=\(depth) doubleSlash=\(url.path.hasPrefix("//")) directIPA=\(url.pathExtension.lowercased() == "ipa")")
        if url.pathExtension.lowercased() == "ipa" {
            let bytes = try await verify(url, referer)
            add(Candidate(url: url, source: source, referer: referer, verifiedBytes: bytes), token: token)
            return
        }
        guard !budget.visited.contains(url.absoluteString) else { return }
        guard budget.visited.count < 16 else { throw VelaError.message("单个入口跳转过多，请在网页中点击目标安装按钮") }
        budget.visited.insert(url.absoluteString)
        let page = try await fetch(url, referer)
        try Task.checkCancellation()
        guard token == generation else { return }
        browser.logDiagnostic("resolver-received", url: nil, detail: "bytes=\(page.data.count) package=\(page.isPackage)")
        await exportCookies(browser)
        try Task.checkCancellation()
        guard token == generation else { return }
        if page.isPackage {
            add(Candidate(url: page.url, source: source == "粘贴链接" ? "服务器下载响应" : source,
                          referer: referer, verifiedBytes: page.totalBytes), token: token)
            return
        }
        let packages = parser.manifest(page.data, base: page.url, source: "安装清单", referer: referer ?? page.url)
        browser.logDiagnostic("resolver-document", url: nil, detail: "bytes=\(page.data.count) packages=\(packages.count)")
        if !packages.isEmpty {
            browser.manifestCount += 1
            browser.resolutionStage = "已解析清单，正在检查安装包"
            var verified = 0
            var lastPackageError: Error?
            for package in packages {
                do {
                    try Task.checkCancellation()
                    let bytes = try await verify(package.url, package.referer)
                    guard token == generation, !Task.isCancelled else { return }
                    browser.logDiagnostic("manifest-probe-ok", url: nil, detail: "bytes=\(bytes ?? -1)")
                    var candidate = package
                    candidate.verifiedBytes = bytes
                    add(candidate, token: token)
                    verified += 1
                } catch {
                    let reason = (error as? VelaError)?.errorDescription ?? "network code=\((error as NSError).code)"
                    guard token == generation, !Task.isCancelled else { return }
                    browser.logDiagnostic("manifest-probe-failed", url: nil, detail: reason)
                    lastPackageError = error
                }
            }
            if verified == 0, let lastPackageError { throw lastPackageError }
            return
        }
        let expectsManifest = original.scheme?.lowercased() == "itms-services" ||
            url.pathExtension.lowercased() == "plist" || url.path.contains("/mdm/plist/")
        if expectsManifest {
            browser.resolutionStage = "解析安装清单"
            if page.data.isEmpty { throw VelaError.message("服务器返回空清单，请重新获取入口") }
        }
        guard let text = String(data: page.data, encoding: .utf8) ?? String(data: page.data, encoding: .utf16) else {
            if expectsManifest { throw VelaError.message("无法解析清单或未找到软件包条目") }
            return
        }
        var lastError: Error?
        let links = parser.scan(text, base: page.url).prefix(64)
        if expectsManifest && links.isEmpty {
            let prefix = text.prefix(256).lowercased()
            if prefix.contains("<html") || prefix.contains("<!doctype html") {
                throw VelaError.message("清单地址返回了网页，请在原分发页重新获取链接")
            }
            throw VelaError.message("清单中没有可用的软件包地址")
        }
        for (link, kind) in links {
            do { try await resolve(link, source: kind == .ipa ? "页面链接" : source, referer: page.url, depth: depth + 1, token: token, budget: budget) }
            catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        if let lastError { throw lastError }
    }
    func delete(_ package: SavedPackage) {
        do {
            if FileManager.default.fileExists(atPath: package.url.path) { try FileManager.default.removeItem(at: package.url) }
            packages.removeAll { $0.id == package.id }
            try PackageStorage.save(packages)
        } catch { status = "删除失败：\(error.localizedDescription)"; browser.note = status }
    }
}

