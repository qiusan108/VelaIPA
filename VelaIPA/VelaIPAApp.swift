import SwiftUI
import UIKit

@main
struct VelaIPAApp: App {
    @UIApplicationDelegateAdaptor(TransferDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("theme") private var theme = 0
    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .tint(.indigo)
                .preferredColorScheme(theme == 0 ? nil : (theme == 1 ? .light : .dark))
                .onAppear { BackgroundJobs.shared.connect(model) }
        }
    }
}

@MainActor
final class TransferDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        let jobs = BackgroundJobs.shared
        jobs.completion = completionHandler
        jobs.reconnect()
    }
}

struct TransferRecord: Codable, Identifiable {
    var id = UUID()
    let url: URL
    let name: String
    var taskID = -1
    var retries = 0
    var message = ""
    var done: Int64 = 0
    var total: Int64 = 0
    var paused = false
    var speed = 0.0
    var staging: URL { BackgroundJobs.folder.appendingPathComponent(id.uuidString + ".part") }
}

@MainActor
final class BackgroundJobs: NSObject, ObservableObject, @preconcurrency URLSessionDownloadDelegate {
    static let shared = BackgroundJobs()
    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Transfers", isDirectory: true)
    }
    private var index: URL { Self.folder.appendingPathComponent("tasks.json") }
    @Published private(set) var records: [TransferRecord] = []
    @Published var warning = ""
    private var samples: [UUID: (Date, Int64)] = [:]
    private var inspecting = Set<UUID>()
    private weak var model: AppModel?
    var completion: (() -> Void)?
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "VelaIPA") + ".transfers")
        config.sessionSendsLaunchEvents = true
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    override init() {
        super.init()
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            var dir = Self.folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try dir.setResourceValues(flags)
            if FileManager.default.fileExists(atPath: index.path) {
                records = try JSONDecoder().decode([TransferRecord].self, from: Data(contentsOf: index))
                for i in records.indices { records[i].speed = 0 }
            }
        } catch { warning = "任务记录读取失败：" + error.localizedDescription }
    }
    private func save() {
        do { try JSONEncoder().encode(records).write(to: index, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { warning = "任务记录保存失败：" + error.localizedDescription }
    }
    func connect(_ model: AppModel) {
        self.model = model
        reconnect()
    }
    func reconnect() {
        let previous = records
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                for job in previous where !self.inspecting.contains(job.id) {
                    guard let i = self.records.firstIndex(where: { $0.id == job.id && $0.taskID == job.taskID && $0.paused == job.paused }) else { continue }
                    if FileManager.default.fileExists(atPath: job.staging.path) {
                        self.inspect(job)
                    } else if job.taskID >= 0 {
                        if let task = tasks.first(where: { $0.taskIdentifier == job.taskID && $0.taskDescription == job.id.uuidString }) {
                            if job.paused { if task.state == .running { task.suspend() } }
                            else if task.state == .suspended { task.resume() }
                        } else {
                            self.records[i].message = "系统任务已中断，请重试"
                            self.records[i].taskID = -1
                        }
                    }
                }
                self.save()
            }
        }
    }
    func add(_ item: Candidate) {
        guard item.url.scheme?.lowercased() == "https", !records.contains(where: { $0.url == item.url }) else { return }
        records.append(TransferRecord(url: item.url, name: item.name))
        launch(records.count - 1)
    }
    private func launch(_ i: Int, delay: TimeInterval = 0) {
        var req = URLRequest(url: records[i].url)
        req.allowsCellularAccess = !UserDefaults.standard.bool(forKey: "wifiOnly")
        let task = session.downloadTask(with: req)
        task.taskDescription = records[i].id.uuidString
        records[i].taskID = task.taskIdentifier
        records[i].paused = false
        records[i].message = delay > 0 ? "等待系统重试 · 第 \(records[i].retries)/2 次" : ""
        if delay > 0 { task.earliestBeginDate = Date().addingTimeInterval(delay) }
        records[i].done = 0
        records[i].speed = 0
        records[i].total = 0
        samples[records[i].id] = (Date(), 0)
        save()
        task.resume()
    }
    func toggle(_ job: TransferRecord) {
        guard let i = records.firstIndex(where: { $0.id == job.id }), !inspecting.contains(job.id) else { return }
        if records[i].taskID < 0 {
            records[i].retries = 0
            launch(i)
            return
        }
        records[i].paused.toggle()
        records[i].speed = 0
        samples.removeValue(forKey: job.id)
        save()
        reconnect()
    }
    func remove(_ job: TransferRecord) {
        guard !inspecting.contains(job.id) else { return }
        records.removeAll { $0.id == job.id }
        samples.removeValue(forKey: job.id)
        save()
        session.getAllTasks { list in list.filter { $0.taskDescription == job.id.uuidString }.forEach { $0.cancel() } }
        try? FileManager.default.removeItem(at: job.staging)
    }
    private func find(_ task: URLSessionTask) -> Int? {
        records.firstIndex { $0.taskID == task.taskIdentifier && $0.id.uuidString == task.taskDescription }
    }
    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData bytes: Int64,
                    totalBytesWritten done: Int64, totalBytesExpectedToWrite total: Int64) {
        guard let i = find(task), !records[i].paused else { return }
        if !records[i].message.isEmpty { records[i].message = "" }
        let id = records[i].id
        let now = Date()
        if let (date, count) = samples[id] {
            let elapsed = now.timeIntervalSince(date)
            if elapsed < 0.5 && done != total { return }
            records[i].speed = Double(max(0, done - count)) / max(0.1, elapsed)
        }
        samples[id] = (now, done)
        records[i].done = done
        records[i].total = total
    }

    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let i = find(task) else { return }
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        guard task.response?.url?.scheme == "https", (200...299).contains(code) else {
            fail(i, "下载响应异常 · HTTP \(code)", retry: [408, 500, 502, 503, 504].contains(code))
            return
        }
        if let http = task.response as? HTTPURLResponse, code == 200,
           http.value(forHTTPHeaderField: "Content-Encoding") == nil, http.expectedContentLength > 0,
           let bytes = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           Int64(bytes) != http.expectedContentLength {
            fail(i, "下载不完整，文件大小与响应不符", retry: true)
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: records[i].staging)
            records[i].message = "正在校验"
            save()
            inspect(records[i])
        } catch { fail(i, error.localizedDescription, retry: false) }
    }
    private func inspect(_ job: TransferRecord) {
        guard let model, inspecting.insert(job.id).inserted else { return }
        Task {
            defer {
                inspecting.remove(job.id)
                save()
                completeIfReady()
            }
            do {
                let file = try await Task.detached(priority: .utility) { try PackageStorage.inspectAndStore(job.staging) }.value
                model.archive(file)
                records.removeAll { $0.id == job.id }
                samples.removeValue(forKey: job.id)
            } catch {
                try? FileManager.default.removeItem(at: job.staging)
                if let i = records.firstIndex(where: { $0.id == job.id }) { fail(i, error.localizedDescription, retry: false) }
            }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let i = find(task) else { return }
        let ns = error as NSError
        fail(i, error.localizedDescription, retry: ns.domain == NSURLErrorDomain && [-1001,-1005,-1009].contains(ns.code))
    }
    private func fail(_ i: Int, _ message: String, retry: Bool) {
        if retry && records[i].retries < 2 && !records[i].paused && !UserDefaults.standard.bool(forKey: "noRetry") {
            records[i].retries += 1
            launch(i, delay: records[i].retries == 1 ? 5 : 30)
        } else {
            records[i].taskID = -1
            records[i].paused = false
            records[i].message = message
            records[i].speed = 0
            save()
        }
    }
    private var finishedEvents = false
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        finishedEvents = true
        completeIfReady()
    }
    private func completeIfReady() {
        guard finishedEvents, inspecting.isEmpty, let callback = completion else { return }
        finishedEvents = false
        completion = nil
        callback()
    }
}
