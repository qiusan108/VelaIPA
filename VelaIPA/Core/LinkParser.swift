import Foundation
import JavaScriptCore

@MainActor
final class LinkParser {
    private let context: JSContext
    init() {
        context = JSContext()!
        if let url = Bundle.main.url(forResource: "LinkScanner", withExtension: "js"),
           let script = try? String(contentsOf: url, encoding: .utf8) {
            context.evaluateScript(script)
        }
    }
    func scan(_ text: String, base: URL) -> [(URL, LinkKind)] {
        guard let scanner = context.objectForKeyedSubscript("VelaLinkScanner"),
              let values = scanner.invokeMethod("scan", withArguments: [text])?.toArray() as? [[String: String]] else { return [] }
        return values.compactMap { item in
            guard let raw = item["raw"], let value = item["kind"], let kind = LinkKind(rawValue: value) else { return nil }
            if kind == .install { return URL(string: raw).map { ($0, kind) } }
            return URLRules.webURL(raw, base: base).map { ($0, kind) }
        }
    }
    func manifest(_ data: Data, base: URL, source: String, referer: URL?) -> [Candidate] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [] }
        return items.prefix(32).flatMap { item -> [Candidate] in
            let metadata = (item["metadata"] as? [String: Any]) ?? [:]
            return ((item["assets"] as? [[String: Any]]) ?? []).compactMap { asset in
                guard asset["kind"] as? String == "software-package",
                      let raw = asset["url"] as? String,
                      let url = URLRules.webURL(raw, base: base) else { return nil }
                return Candidate(url: url, source: source, referer: referer,
                                 title: metadata["title"] as? String,
                                 version: metadata["bundle-version"] as? String)
            }
        }
    }
}

