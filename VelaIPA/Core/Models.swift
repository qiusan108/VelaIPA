import Foundation

enum LinkKind: String { case ipa, manifest, install, testflight }

struct Candidate: Identifiable, Equatable {
    let url: URL
    let source: String
    let referer: URL?
    var title: String?
    var version: String?
    var verifiedBytes: Int64?
    var id: String { url.absoluteString }
    var name: String { title ?? (url.lastPathComponent.isEmpty ? "安装包" : url.lastPathComponent) }
}

enum TestFlightInviteState: String, Equatable {
    case available
    case full
    case notAccepting
    case unavailable

    var label: String {
        switch self {
        case .available: return "可加入"
        case .full: return "测试名额已满"
        case .notAccepting: return "暂不接受新测试者"
        case .unavailable: return "邀请不可用"
        }
    }
}

struct TestFlightInvite: Equatable {
    let url: URL
    let code: String
    let appName: String?
    let description: String?
    let state: TestFlightInviteState

    var displayName: String { appName ?? "TestFlight Beta" }
}

enum TestFlightInspector {
    static func code(from url: URL) -> String? {
        guard url.host?.lowercased() == "testflight.apple.com" else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0].lowercased() == "join" else { return nil }
        let code = String(parts[1])
        guard code.count >= 4, code.count <= 32,
              code.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return code
    }

    static func parse(_ data: Data, url: URL) -> TestFlightInvite? {
        guard let code = code(from: url),
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return nil }
        let normalized = decodeEntities(stripTags(html))
        let lower = normalized.lowercased()

        let state: TestFlightInviteState
        if lower.contains("this beta is full") {
            state = .full
        } else if lower.contains("this beta isn't accepting any new testers right now")
                    || lower.contains("this beta isn’t accepting any new testers right now") {
            state = .notAccepting
        } else if lower.contains("view in testflight") {
            state = .available
        } else {
            state = .unavailable
        }

        let title = capture(html, pattern: #"<title[^>]*>\s*Join the (.*?) beta\s*-\s*TestFlight\s*-\s*Apple\s*</title>"#)
            .map { decodeEntities(stripTags($0)).trimmingCharacters(in: .whitespacesAndNewlines) }

        var description: String?
        if let name = title {
            let marker = "View \(name) Beta"
            if let range = normalized.range(of: marker, options: [.caseInsensitive]) {
                let tail = normalized[range.upperBound...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let stopMarkers = ["View in TestFlight", "Testing Apps with TestFlight", "This beta is full", "This beta isn't accepting"]
                var end = tail.endIndex
                for marker in stopMarkers {
                    if let r = tail.range(of: marker, options: [.caseInsensitive]), r.lowerBound < end { end = r.lowerBound }
                }
                let value = tail[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { description = String(value.prefix(500)) }
            }
        }

        return TestFlightInvite(url: url, code: code, appName: title, description: description, state: state)
    }

    private static func capture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func stripTags(_ html: String) -> String {
        let text = html.replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func decodeEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}

struct SavedPackage: Identifiable, Codable {
    let id: UUID
    let filename: String
    let name: String
    let bundleID: String
    let version: String
    let bytes: Int64
    let sha256: String
    let date: Date
    var signedResources: Bool? = nil
    var hasProfile: Bool? = nil
    var minimumOS: String? = nil
    var iconData: Data? = nil
    var url: URL { PackageStorage.directory.appendingPathComponent(filename) }
}

enum VelaError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let value): return value }
    }
}

enum URLRules {
    static func webURL(_ text: String, base: URL? = nil) -> URL? {
        guard text.utf8.count <= 16_384,
              let url = URL(string: text, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
    static func input(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("itms-services://") { return URL(string: value) }
        let first = value.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? value
        return webURL(first.contains("://") ? first : "https://" + first)
    }
    static func manifestURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "itms-services",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
              items.first(where: { $0.name == "action" })?.value == "download-manifest",
              let raw = items.first(where: { $0.name == "url" })?.value else { return nil }
        // URLComponents decodes the wrapper exactly once. Do not decode the signed inner URL again.
        return webURL(raw)
    }
    static func referer(_ source: URL?, for target: URL) -> String? {
        guard let source, var parts = URLComponents(url: source, resolvingAgainstBaseURL: false) else { return nil }
        if source.scheme == "https" && target.scheme != "https" { return nil }
        parts.fragment = nil; parts.user = nil; parts.password = nil
        if source.host != target.host || source.scheme != target.scheme || source.port != target.port {
            parts.path = "/"; parts.query = nil
        }
        return parts.string
    }
}

