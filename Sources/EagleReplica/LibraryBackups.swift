import Foundation
import CryptoKit
import Darwin

/// Only new ordinary snapshots are subject to rolling retention. Original UUID
/// snapshots and explicit recovery points are outside that namespace.
nonisolated struct LibraryBackups: Sendable {
    let root: URL
    private var base: URL { root.appendingPathComponent("sync-backups", isDirectory: true) }
    private var ordinary: URL { base.appendingPathComponent("ordinary", isDirectory: true) }
    private var protected: URL { base.appendingPathComponent("protected", isDirectory: true) }
    private var fm: FileManager { .default }

    struct Entry: Identifiable, Sendable {
        let url: URL
        let date: Date
        let size: Int64
        let downloaded: Bool
        let allocated: Int64
        var id: URL { url }
        var legacy: Bool { UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil }
        var isProtected: Bool { legacy || url.deletingLastPathComponent().lastPathComponent == "protected" }
    }

    struct Usage: Sendable {
        let assets: Int64
        let thumbnails: Int64
        let history: [Entry]
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func key(_ data: Data) throws -> String {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = object["items"] as? [[String: Any]], object["folders"] is [String] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        object.removeValue(forKey: "lastSelection")
        for i in items.indices { items[i].removeValue(forKey: "lastOpenedAt") }
        object["items"] = items
        return digest(try LibrarySyncCodec.encode(object))
    }

    // The library itself may legitimately be a symlink into iCloud Drive.
    // Never follow links inside the backup tree or download placeholders during cleanup.
    private func checkDirectory(_ dir: URL) throws {
        var info = stat()
        guard [base.path, ordinary.path, protected.path].contains(dir.path),
              lstat(base.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    private static func entry(_ url: URL) -> Entry? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let date = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        return Entry(url: url, date: date, size: info.st_size, downloaded: info.st_flags & UInt32(SF_DATALESS) == 0,
                     allocated: info.st_blocks * 512)
    }

    private func files(_ dir: URL) throws -> [Entry] {
        guard fm.fileExists(atPath: dir.path) else { return [] }
        try checkDirectory(dir)
        return try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).compactMap { url in
            guard url.pathExtension == "json" else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            guard dir == base ? UUID(uuidString: name) != nil : name.count == 64 && name.allSatisfy(\.isHexDigit)
            else { return nil }
            return Self.entry(dir.appendingPathComponent(url.lastPathComponent))
        }.sorted { $0.date > $1.date }
    }

    func usage() throws -> Usage {
        func size(_ name: String) throws -> Int64 {
            let dir = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: dir.path) else { return 0 }
            return try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .compactMap(Self.entry).reduce(0) { $0 + $1.size }
        }
        let all = try files(base) + files(ordinary) + files(protected)
        return try Usage(assets: size("assets"), thumbnails: size("thumbnails"), history: all.sorted { $0.date > $1.date })
    }

    func read(_ item: Entry) throws -> Data {
        try checkDirectory(item.url.deletingLastPathComponent())
        guard let current = Self.entry(item.url), current.downloaded,
              current.date == item.date, current.size == item.size else { throw CocoaError(.fileReadUnknown) }
        let data = try Data(contentsOf: item.url)
        if !item.legacy, try Self.key(data) != item.url.deletingPathExtension().lastPathComponent {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    func save(_ data: Data, protected important: Bool = false) throws {
        let name = try Self.key(data) + ".json"
        let normal = ordinary.appendingPathComponent(name)
        let safe = protected.appendingPathComponent(name)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try checkDirectory(base)
        for dir in [ordinary, protected] where fm.fileExists(atPath: dir.path) { try checkDirectory(dir) }
        if !important, data.count > 200_000_000 {
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSLocalizedDescriptionKey: "索引超过 200 MB，无法创建普通备份"])
        }
        if let existing = Self.entry(safe) {
            _ = try read(existing)
            return
        } else if let existing = Self.entry(normal) {
            _ = try read(existing)
            if important {
                try fm.createDirectory(at: protected, withIntermediateDirectories: true)
                try fm.moveItem(at: normal, to: safe)
            } else if existing.date.timeIntervalSinceNow < -30 * 86_400 {
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: normal.path)
            } else {
                return
            }
        } else {
            let dest = important ? safe : normal
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let staging = dest.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".tmp")
            try data.write(to: staging, options: .withoutOverwriting)
            defer { _ = unlink(staging.path) }
            try fm.moveItem(at: staging, to: dest)
            guard let entry = Self.entry(dest), try read(entry) == data else { throw CocoaError(.fileWriteUnknown) }
        }
        if !important { try prune() }
    }

    func prune(now: Date = Date(), byteLimit: Int64 = 200_000_000) throws {
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        var total: Int64 = 0
        for (rank, item) in try files(ordinary).enumerated() {
            total += item.size
            if rank >= 30 || item.date < cutoff || total > byteLimit {
                guard item.downloaded, (try? read(item)) != nil else { continue }
                try remove(item)
            }
        }
    }

    private func remove(_ item: Entry) throws {
        try checkDirectory(item.url.deletingLastPathComponent())
        guard let current = Self.entry(item.url), current.date == item.date,
              current.size == item.size, current.downloaded else { throw CocoaError(.fileWriteUnknown) }
        // unlink cannot recursively remove a directory substituted for a file.
        if unlink(item.url.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func verify(_ files: [URL]) throws {
        for file in Set(files) {
            guard let original = entry(file), original.downloaded, original.size > 0,
                  FileManager.default.isReadableFile(atPath: file.path) else { throw LibrarySyncError.invalidAsset }
            let name = file.deletingPathExtension().lastPathComponent
            if name.count == 64 && name.allSatisfy(\.isHexDigit) {
                guard try digest(Data(contentsOf: file, options: .mappedIfSafe)) == name else {
                    throw LibrarySyncError.invalidAsset
                }
            }
        }
    }

    // This is an explicit, restartable migration. Each pass processes only
    // locally available UUID files. No marker can hide newly downloaded files.
    @concurrent func deduplicate(store: LibraryStore) async throws -> Int {
        var groups: [String: [Entry]] = [:]
        for item in try files(base) where item.downloaded {
            try Task.checkCancellation()
            let hash = try Self.digest(read(item))
            groups[hash, default: []].append(item)
        }
        var references = Set<String>()
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let meta = Self.entry(url), meta.size > 0 else { continue }
            guard meta.downloaded else { throw CocoaError(.fileReadUnknown) }
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            for match in text.matches(of: /[0-9a-fA-F-]{36}\.json/) {
                references.insert(String(match.output).lowercased())
            }
        }
        var removed = 0
        for (hash, group) in groups where group.count > 1 {
            let keeper = group[0]
            let bytes = try read(keeper)
            guard Self.digest(bytes) == hash,
                  let originals = try? await store.validateBackup(bytes, root: root),
                  (try? Self.verify(originals)) != nil else { continue }
            for candidate in group.dropFirst() where !references.contains(candidate.url.lastPathComponent.lowercased()) {
                try Task.checkCancellation()
                guard try read(candidate) == bytes, try read(keeper) == bytes else { throw CocoaError(.fileReadCorruptFile) }
                try remove(candidate)
                removed += 1
            }
        }
        return removed
    }
}
