import Foundation

enum ExtractError: Error {
    case needPassword
    case wrongPassword
    case cancelled
    /// The folder next to the archive cannot be written to.
    case destinationNotWritable
    case failed(String)
}

/// Unpacks an archive the way Archive Utility unpacks a zip: into a new folder next to it.
struct Extractor {
    let archive: URL
    /// Returns false to cancel. Called on the extracting thread.
    var onProgress: (Double) -> Bool = { _ in true }

    init(opening url: URL) {
        archive = Self.firstVolume(of: url)
    }

    /// Returns the folder that was created. Nothing is left behind on failure.
    func extract(into parent: URL? = nil, password: String? = nil) throws -> URL {
        let fm = FileManager.default
        let parent = parent ?? archive.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".RarOpener-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        } catch {
            throw ExtractError.destinationNotWritable
        }
        defer { Self.removeTree(staging) }

        try unpack(to: staging, password: password)
        try Self.copyQuarantine(from: archive, toTree: staging)

        // One folder inside: use it as is. Anything else goes into a folder named after the archive.
        let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        let source: URL
        let name: String
        if items.count == 1, Self.isRealDirectory(items[0]) {
            source = items[0]
            name = items[0].lastPathComponent
        } else {
            source = staging
            name = Self.folderName(for: archive)
        }
        return try Self.move(source, into: parent, as: name)
    }

    private func unpack(to dir: URL, password: String?) throws {
        final class Box { let call: (Double) -> Bool; init(_ c: @escaping (Double) -> Bool) { call = c } }
        let box = Box(onProgress)
        var detail = [CChar](repeating: 0, count: 4096)
        let status = withExtendedLifetime(box) {
            rx_extract(archive.path, dir.path, password, { done, total, ctx in
                let box = Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue()
                return box.call(total > 0 ? min(1, Double(done) / Double(total)) : 0)
            }, Unmanaged.passUnretained(box).toOpaque(), &detail, detail.count)
        }
        let info = String(cString: detail)
        switch status {
        case RX_OK: return
        case RX_NEED_PASSWORD: throw ExtractError.needPassword
        case RX_WRONG_PASSWORD: throw ExtractError.wrongPassword
        case RX_CANCELLED: throw ExtractError.cancelled
        case RX_MISSING_VOLUME:
            throw ExtractError.failed(L("error.volume", (info as NSString).lastPathComponent))
        case RX_CORRUPT: throw ExtractError.failed(L("error.corrupt", info))
        case RX_NOT_RAR: throw ExtractError.failed(L("error.notrar"))
        case RX_CANNOT_READ: throw ExtractError.failed(L("error.read"))
        case RX_CANNOT_WRITE: throw ExtractError.failed(L("error.write", info))
        case RX_NO_MEMORY: throw ExtractError.failed(L("error.memory"))
        default: throw ExtractError.failed(L("error.unknown"))
        }
    }

    // MARK: - Names

    /// "x.part3.rar" → "x.part1.rar" (keeping the zero padding), if that file exists.
    static func firstVolume(of url: URL) -> URL {
        let name = url.lastPathComponent
        guard let r = name.range(of: #"(?<=\.part)\d+(?=\.rar$)"#, options: [.regularExpression, .caseInsensitive])
        else { return url }
        let digits = name[r].count
        let first = name.replacingCharacters(in: r, with: String(repeating: "0", count: digits - 1) + "1")
        let candidate = url.deletingLastPathComponent().appendingPathComponent(first)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : url
    }

    static func folderName(for archive: URL) -> String {
        let name = archive.lastPathComponent
            .replacingOccurrences(of: #"(\.part\d+)?\.rar$"#, with: "", options: [.regularExpression, .caseInsensitive])
        // A leading dot would make the result invisible in Finder.
        let visible = String(name.drop { $0 == "." })
        return visible.isEmpty ? "Archive" : visible
    }

    // MARK: - Files

    private static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// Never overwrites: "Name", "Name 2", "Name 3"…
    private static func move(_ source: URL, into parent: URL, as name: String) throws -> URL {
        // Renaming a directory needs write permission on it, which the archive may have removed.
        var st = stat()
        lstat(source.path, &st)
        chmod(source.path, st.st_mode & 0o7777 | 0o700)
        for n in 1... {
            let target = parent.appendingPathComponent(n == 1 ? name : "\(name) \(n)", isDirectory: true)
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            if errno == EEXIST { continue }
            if errno == ENOTSUP { // Some network and FAT volumes have no exclusive rename.
                if (try? target.checkResourceIsReachable()) == true { continue }
                try FileManager.default.moveItem(at: source, to: target)
                return target
            }
            break
        }
        throw ExtractError.failed(L("error.write", name))
    }

    /// Files from a downloaded archive must stay marked as downloaded, or Gatekeeper
    /// would not check the apps and scripts among them.
    private static func copyQuarantine(from archive: URL, toTree root: URL) throws {
        let key = "com.apple.quarantine"
        let size = getxattr(archive.path, key, nil, 0, 0, 0)
        guard size > 0 else { return }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(archive.path, key, &value, size, 0, 0) == size else { return }

        try walk(root) { path, mode in
            // Links carry no content of their own.
            if mode & S_IFMT == S_IFLNK { return }
            let locked = mode & 0o200 == 0
            if locked { chmod(path, mode & 0o7777 | 0o200) }
            defer { if locked { chmod(path, mode & 0o7777) } }
            if setxattr(path, key, value, size, 0, XATTR_NOFOLLOW) != 0, errno != ENOTSUP {
                throw ExtractError.failed(L("error.write", (path as NSString).lastPathComponent))
            }
        }
    }

    private static func walk(_ root: URL, _ visit: (String, mode_t) throws -> Void) throws {
        var st = stat()
        guard lstat(root.path, &st) == 0 else { return }
        if st.st_mode & S_IFMT == S_IFDIR {
            let blocked = st.st_mode & 0o500 != 0o500
            if blocked { chmod(root.path, st.st_mode & 0o7777 | 0o500) }
            defer { if blocked { chmod(root.path, st.st_mode & 0o7777) } }
            for item in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try walk(item, visit)
            }
        }
        try visit(root.path, st.st_mode)
    }

    private static func removeTree(_ root: URL) {
        let fm = FileManager.default
        guard (try? root.checkResourceIsReachable()) == true else { return }
        if (try? fm.removeItem(at: root)) != nil { return }
        // Read-only folders from the archive block deletion: unlock them and try again.
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in e where isRealDirectory(url) { chmod(url.path, 0o700) }
        }
        try? fm.removeItem(at: root)
    }
}

func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), arguments: args)
}
