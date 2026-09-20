import Foundation

/// Recovery URLs come from the entry page or an accepted main-frame HTML response.
/// Provisional navigations and profile responses never replace them.
struct BrowserLocation {
    private(set) var entry: URL?
    private(set) var document: URL?
    var recovery: URL? { document ?? entry }
    static func isAuxiliary(_ url: URL) -> Bool {
        ["mobileconfig", "mobileprovision", "ipa", "plist"].contains(url.pathExtension.lowercased())
    }
    mutating func begin(_ url: URL) {
        entry = url; document = nil
    }
    mutating func accept(_ url: URL, mime: String, mainFrame: Bool, status: Int) {
        guard mainFrame, (200..<300).contains(status),
              URLRules.webURL(url.absoluteString) != nil, !Self.isAuxiliary(url),
              ["text/html", "application/xhtml+xml"].contains(mime.lowercased()) else { return }
        document = url
    }
}

