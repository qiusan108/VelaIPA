import Foundation
import CryptoKit

/// Inspects configuration-profile structure only. It never installs, enrolls, or submits device identifiers.
enum ProfileKind: String {
    case mdm = "MDM 设备管理"
    case deviceInformation = "设备信息采集"
    case configuration = "配置描述文件"
    case unknown = "类型未确认"
}

struct ProfileAnalysis: Equatable {
    let kind: ProfileKind
    let fingerprint: String
    let enrollmentFingerprint: String?
    let decodedCMS: Bool
    let checkInHost: String?
    let serverHost: String?
    let hasTopic: Bool
    let hasIdentityCertificateUUID: Bool
    let profileServiceHost: String?
    let bytes: Int
}

struct ProfileInspector {
    private static let maxBytes = 2 * 1024 * 1024

    static func isProfile(url: URL, filename: String = "", mime: String = "") -> Bool {
        url.pathExtension.lowercased() == "mobileconfig"
            || filename.lowercased().hasSuffix(".mobileconfig")
            || mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } == "application/x-apple-aspen-config"
    }

    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func inspect(_ data: Data) -> ProfileKind {
        analyze(data).kind
    }

    static func analyze(_ data: Data) -> ProfileAnalysis {
        let rawFingerprint = fingerprint(data)
        guard data.count <= maxBytes else {
            return ProfileAnalysis(kind: .unknown, fingerprint: rawFingerprint, enrollmentFingerprint: nil, decodedCMS: false,
                                   checkInHost: nil, serverHost: nil, hasTopic: false,
                                   hasIdentityCertificateUUID: false, profileServiceHost: nil, bytes: data.count)
        }

        var payloadData = data
        var decodedCMS = false
        var root = plistRoot(payloadData)
        if root == nil, let content = cmsContent(data), content.count <= maxBytes {
            payloadData = content
            root = plistRoot(content)
            decodedCMS = root != nil
        }

        guard let root, let type = root["PayloadType"] as? String else {
            return ProfileAnalysis(kind: .unknown, fingerprint: rawFingerprint, enrollmentFingerprint: nil, decodedCMS: decodedCMS,
                                   checkInHost: nil, serverHost: nil, hasTopic: false,
                                   hasIdentityCertificateUUID: false, profileServiceHost: nil, bytes: data.count)
        }

        if let mdm = mdmPayload(root, depth: 0) {
            return ProfileAnalysis(
                kind: .mdm,
                fingerprint: rawFingerprint,
                enrollmentFingerprint: enrollmentFingerprint(root: root, mdm: mdm),
                decodedCMS: decodedCMS,
                checkInHost: host(mdm["CheckInURL"]),
                serverHost: host(mdm["ServerURL"]),
                hasTopic: nonempty(mdm["Topic"]),
                hasIdentityCertificateUUID: nonempty(mdm["IdentityCertificateUUID"]),
                profileServiceHost: nil,
                bytes: data.count
            )
        }

        if type == "Profile Service", let content = root["PayloadContent"] as? [String: Any],
           content["URL"] is String, content["DeviceAttributes"] is [String] {
            return ProfileAnalysis(kind: .deviceInformation, fingerprint: rawFingerprint, enrollmentFingerprint: nil, decodedCMS: decodedCMS,
                                   checkInHost: nil, serverHost: nil, hasTopic: false,
                                   hasIdentityCertificateUUID: false, profileServiceHost: host(content["URL"]), bytes: data.count)
        }

        return ProfileAnalysis(kind: type == "Configuration" ? .configuration : .unknown,
                               fingerprint: rawFingerprint, enrollmentFingerprint: nil, decodedCMS: decodedCMS,
                               checkInHost: nil, serverHost: nil, hasTopic: false,
                               hasIdentityCertificateUUID: false, profileServiceHost: nil, bytes: data.count)
    }

    private static func plistRoot(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private struct DERItem {
        let tag: UInt8
        let content: Range<Int>
        let next: Int
    }

    /// Extracts encapsulated content from a DER CMS SignedData object.
    /// This is intentionally a parser only: it does not verify signatures or decrypt EnvelopedData.
    private static func cmsContent(_ data: Data) -> Data? {
        let signedDataOID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]
        guard let outer = derItem(data, at: 0, limit: data.count), outer.tag == 0x30 else { return nil }
        var cursor = outer.content.lowerBound

        guard let oid = derItem(data, at: cursor, limit: outer.content.upperBound), oid.tag == 0x06,
              Array(data[oid.content]) == signedDataOID else { return nil }
        cursor = oid.next

        guard let explicit = derItem(data, at: cursor, limit: outer.content.upperBound), explicit.tag == 0xA0,
              let signed = derItem(data, at: explicit.content.lowerBound, limit: explicit.content.upperBound), signed.tag == 0x30 else {
            return nil
        }

        cursor = signed.content.lowerBound
        guard let version = derItem(data, at: cursor, limit: signed.content.upperBound), version.tag == 0x02 else { return nil }
        cursor = version.next
        guard let digests = derItem(data, at: cursor, limit: signed.content.upperBound), digests.tag == 0x31 else { return nil }
        cursor = digests.next
        guard let encap = derItem(data, at: cursor, limit: signed.content.upperBound), encap.tag == 0x30 else { return nil }

        var inner = encap.content.lowerBound
        guard let contentType = derItem(data, at: inner, limit: encap.content.upperBound), contentType.tag == 0x06 else { return nil }
        inner = contentType.next
        guard inner < encap.content.upperBound,
              let wrapper = derItem(data, at: inner, limit: encap.content.upperBound), wrapper.tag == 0xA0 else { return nil }

        return octetContent(data, range: wrapper.content)
    }

    private static func derItem(_ data: Data, at offset: Int, limit: Int) -> DERItem? {
        guard offset >= 0, offset + 2 <= limit, limit <= data.count else { return nil }
        let tag = data[offset]
        let firstLength = data[offset + 1]
        var cursor = offset + 2
        var length = 0

        if firstLength < 0x80 {
            length = Int(firstLength)
        } else {
            let count = Int(firstLength & 0x7F)
            guard count > 0, count <= 4, cursor + count <= limit else { return nil } // BER indefinite lengths are not accepted.
            for _ in 0..<count {
                guard length <= (Int.max >> 8) else { return nil }
                length = (length << 8) | Int(data[cursor])
                cursor += 1
            }
        }

        guard length >= 0, cursor <= limit, length <= limit - cursor else { return nil }
        let end = cursor + length
        return DERItem(tag: tag, content: cursor..<end, next: end)
    }

    private static func octetContent(_ data: Data, range: Range<Int>) -> Data? {
        guard let first = derItem(data, at: range.lowerBound, limit: range.upperBound) else { return nil }
        if first.tag == 0x04 { return Data(data[first.content]) }
        guard first.tag == 0x24 else { return nil } // constructed OCTET STRING
        var cursor = first.content.lowerBound
        var result = Data()
        while cursor < first.content.upperBound {
            guard let part = derItem(data, at: cursor, limit: first.content.upperBound), part.tag == 0x04 else { return nil }
            result.append(contentsOf: data[part.content])
            cursor = part.next
        }
        return result
    }

    private static func mdmPayload(_ node: [String: Any], depth: Int) -> [String: Any]? {
        guard depth < 16 else { return nil }
        if node["PayloadType"] as? String == "com.apple.mdm" { return node }
        for child in node["PayloadContent"] as? [[String: Any]] ?? [] {
            if let found = mdmPayload(child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func enrollmentFingerprint(root: [String: Any], mdm: [String: Any]) -> String? {
        let values: [String] = [
            root["PayloadUUID"], root["PayloadIdentifier"],
            mdm["PayloadUUID"], mdm["PayloadIdentifier"],
            mdm["CheckInURL"], mdm["ServerURL"], mdm["Topic"], mdm["IdentityCertificateUUID"]
        ].compactMap { $0 as? String }.filter { !$0.isEmpty }
        guard !values.isEmpty else { return nil }
        return fingerprint(Data(values.joined(separator: "\u{1F}").utf8))
    }

    private static func host(_ value: Any?) -> String? {
        guard let raw = value as? String, let url = URL(string: raw), let host = url.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    private static func nonempty(_ value: Any?) -> Bool {
        guard let string = value as? String else { return false }
        return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

