import Foundation

struct FetchedPage {
    let url: URL
    let data: Data
    let isPackage: Bool
    var totalBytes: Int64? = nil
}

/// Handles cancellation before or after URLSession task creation without a race.
private final class FetchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false
    func start(_ task: URLSessionTask) {
        lock.lock(); self.task = task; let shouldCancel = cancelled; lock.unlock()
        if shouldCancel { task.cancel() }
        task.resume()
    }
    func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
    }
}

/// Metadata GET with a hard body limit. Uses the URL-loading cookie jar, not copied Cookie headers.
final class BoundedFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var continuation: CheckedContinuation<FetchedPage, Error>?
    private var body = Data()
    private var finalURL: URL?
    private var redirects = 0
    private var packageHint = false
    private var packageTotalBytes: Int64?
    private static let limit = 2 * 1024 * 1024

    static func get(_ url: URL, referer: URL?) async throws -> FetchedPage {
        try await run(url, referer: referer, forcePackageProbe: false)
    }

    static func probePackage(_ url: URL, referer: URL?) async throws -> Int64? {
        let page = try await run(url, referer: referer, forcePackageProbe: true)
        guard page.isPackage else { throw VelaError.message("候选地址没有返回 IPA 文件") }
        return page.totalBytes
    }

    private static func run(_ url: URL, referer: URL?, forcePackageProbe: Bool) async throws -> FetchedPage {
        let cancellation = FetchCancellation()
        return try await withTaskCancellationHandler(operation: {
          try Task.checkCancellation()
          return try await withCheckedThrowingContinuation { continuation in
            let fetch = BoundedFetch()
            fetch.continuation = continuation
            fetch.packageHint = forcePackageProbe
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = .shared
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 40
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            fetch.session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            request.setValue(URLRules.referer(referer, for: url), forHTTPHeaderField: "Referer")
            if forcePackageProbe { request.setValue("bytes=0-3", forHTTPHeaderField: "Range") }
            let task = fetch.session!.dataTask(with: request)
            cancellation.start(task)
          }
        }, onCancel: { cancellation.cancel() })
    }
    private func finish(_ result: Result<FetchedPage, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
        session?.invalidateAndCancel()
        session = nil
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, let url = response.url else {
            completionHandler(.cancel); finish(.failure(VelaError.message("无法读取服务器响应"))); return
        }
        finalURL = url
        guard (200..<300).contains(response.statusCode) else {
            completionHandler(.cancel)
            finish(.failure(VelaError.message("服务器返回 HTTP \(response.statusCode)，可在网页中完成登录后重试"))); return
        }
        let name = response.suggestedFilename ?? ""
        let mime = response.mimeType?.lowercased() ?? ""
        packageHint = packageHint
            || name.lowercased().hasSuffix(".ipa")
            || url.pathExtension.lowercased() == "ipa"
            || ["application/octet-stream", "application/zip", "application/x-zip-compressed"].contains(mime)
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/"),
           let total = Int64(contentRange[contentRange.index(after: slash)...]), total > 0 {
            packageTotalBytes = total
        } else if response.expectedContentLength > 0 {
            packageTotalBytes = response.expectedContentLength
        }
        if packageHint {
            completionHandler(.allow); return
        }
        if response.expectedContentLength > Int64(Self.limit) {
            completionHandler(.cancel)
            finish(.failure(VelaError.message("页面响应过大，请用网页模式识别下载"))); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard continuation != nil else { return }
        if packageHint {
            if body.count < 4 { body.append(data.prefix(4 - body.count)) }
            guard body.count >= 4 else { return }
            guard body.starts(with: [0x50, 0x4b, 0x03, 0x04]), let url = finalURL else {
                finish(.failure(VelaError.message("候选地址没有返回有效的 ZIP/IPA 文件头"))); return
            }
            finish(.success(FetchedPage(url: url, data: Data(), isPackage: true, totalBytes: packageTotalBytes)))
            return
        }
        if body.count + data.count > Self.limit {
            finish(.failure(VelaError.message("页面超过 2 MB，请使用网页模式"))); return
        }
        body.append(data)
        if body.starts(with: [0x50, 0x4b, 0x03, 0x04]), let url = finalURL {
            finish(.success(FetchedPage(url: url, data: Data(), isPackage: true, totalBytes: packageTotalBytes)))
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else if packageHint { finish(.failure(VelaError.message("服务器没有返回有效的 IPA 文件内容"))) }
        else if let url = finalURL { finish(.success(FetchedPage(url: url, data: body, isPackage: false))) }
        else { finish(.failure(VelaError.message("服务器没有返回地址"))) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 10, let url = request.url, URLRules.webURL(url.absoluteString) != nil,
              !(response.url?.scheme == "https" && url.scheme != "https") else {
            completionHandler(nil); finish(.failure(VelaError.message("跳转过多或出现不支持的跳转，请打开网页查看"))); return
        }
        var next = request
        if response.url?.host != url.host {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        next.setValue(URLRules.referer(response.url, for: url), forHTTPHeaderField: "Referer")
        completionHandler(next)
    }
}

