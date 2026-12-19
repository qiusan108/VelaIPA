import ImageIO
import UIKit
import Foundation
import CryptoKit

enum PackageStorage {
    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Packages", isDirectory: true)
    }
    static var indexURL: URL { directory.appendingPathComponent("index.json") }
    static func prepare() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    static func load() -> [SavedPackage] {
        guard let data = try? Data(contentsOf: indexURL), let files = try? JSONDecoder().decode([SavedPackage].self, from: data) else { return [] }
        var ids = Set<UUID>()
        var names = Set<String>()
        return files.filter {
            $0.filename == $0.url.lastPathComponent && isPackageFile($0.url)
                && ids.insert($0.id).inserted && names.insert($0.filename).inserted
        }
    }
    static func save(_ files: [SavedPackage]) throws {
        try prepare()
        try JSONEncoder().encode(files).write(to: indexURL, options: .atomic)
    }
    static func isPackageFile(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "ipa",
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false
    }
    static func recover(excluding known: Set<String>) throws -> ([SavedPackage], Int) {
        try prepare()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var recovered: [SavedPackage] = []
        var skipped = 0
        for url in files where !known.contains(url.lastPathComponent) && isPackageFile(url) {
            do {
                let item = try inspectAndStore(url, existing: true)
                recovered.append(item)
            } catch { skipped += 1 }
        }
        return (recovered, skipped)
    }
    static func inspectAndStore(_ input: URL, existing: Bool = false) throws -> SavedPackage {
        var pointer: UnsafeMutablePointer<UInt8>?
        var count = 0
        var root: UnsafeMutablePointer<CChar>?
        var error = [CChar](repeating: 0, count: 256)
        let errorCapacity = error.count
        let ok = input.path.withCString { vela_read_ipa($0, &pointer, &count, &root, &error, errorCapacity) }
        guard ok == 1, let pointer, let root else {
            throw VelaError.message("文件未通过 IPA 结构检查：" + String(cString: error))
        }
        defer { vela_free(pointer); vela_free(root) }
        let data = Data(bytes: pointer, count: count)
        guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bundle = info["CFBundleIdentifier"] as? String, !bundle.isEmpty,
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              !executable.contains("/"), !executable.contains("\\") else {
            throw VelaError.message("安装包缺少有效的应用标识或可执行文件信息")
        }
        let executablePath = String(cString: root) + "/" + executable
        guard input.path.withCString({ path in executablePath.withCString { vela_has_entry(path, $0) } }) == 1 else {
            throw VelaError.message("安装包缺少主可执行文件")
        }
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? bundle
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) ?? "未知版本"
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk); total += Int64(chunk.count)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let id = UUID()
        let safeName = name.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted).joined(separator: "_")
        let filename = existing ? input.lastPathComponent : String(safeName.prefix(60)) + "-" + String(id.uuidString.prefix(8)) + ".ipa"
        try prepare()
        let destination = directory.appendingPathComponent(filename)
        if !existing { try FileManager.default.moveItem(at: input, to: destination) }
        let prefix = String(cString: root) + "/"
        func exists(_ name: String) -> Bool {
            destination.path.withCString { path in (prefix + name).withCString { vela_has_entry(path, $0) } } == 1
        }
        var saved = SavedPackage(id: id, filename: filename, name: name, bundleID: bundle,
                            version: version, bytes: total, sha256: hash, date: Date())
        saved.signedResources = exists("_CodeSignature/CodeResources")
        saved.hasProfile = exists("embedded.mobileprovision")
        saved.minimumOS = info["MinimumOSVersion"] as? String
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = (primary?["CFBundleIconFiles"] as? [String]) ?? (info["CFBundleIconFiles"] as? [String]) ?? ["AppIcon60x60", "Icon"]
        outer: for base in names.suffix(2).reversed() where !base.contains("/") && base.utf8.count < 128 {
            for suffix in ["@3x.png", "@2x.png", ".png"] {
                var buf: UnsafeMutablePointer<UInt8>?
                var n = 0
                let path = prefix + (base as NSString).deletingPathExtension + suffix
                guard destination.path.withCString({ file in path.withCString { vela_icon(file, $0, &buf, &n) } }) == 1, let buf else { continue }
                defer { vela_free(buf) }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 120]
                if let source = CGImageSourceCreateWithData(Data(bytes: buf, count: n) as CFData, nil),
                   let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    saved.iconData = UIImage(cgImage: image).pngData()
                    break outer
                }
            }
        }
        return saved
    }
}

