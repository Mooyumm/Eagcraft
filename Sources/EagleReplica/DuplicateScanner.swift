import AppKit
import CryptoKit
import Foundation
import Vision

enum DuplicateScanMode: String, CaseIterable, Identifiable, Sendable {
    case exact = "相同文件"
    case similar = "相似图像"
    var id: String { rawValue }
}

struct DuplicateGroup: Identifiable {
    let id = UUID()
    var items: [LibraryItem]
}

@MainActor
enum DuplicateScanner {
    static let defaultVisionDistance: Float = 0.12

    static func sources(_ items: [LibraryItem], store: LibraryStore) -> [DuplicateScanSource] {
        items.compactMap { item in
            store.imageCandidates(for: item).first.map {
                DuplicateScanSource(id: item.id, url: $0, createdAt: item.createdAt)
            }
        }
    }

    static func scan(_ items: [LibraryItem], mode: DuplicateScanMode, store: LibraryStore) async -> [DuplicateGroup] {
        let root = store.libraryURL
        let revision = store.saveRevision
        let ids = await DuplicateScanWorker.shared.scan(sources(items, store: store), mode: mode)
        guard !Task.isCancelled, store.libraryURL == root, store.saveRevision == revision else { return [] }
        let current = Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0) })
        return ids.map { DuplicateGroup(items: $0.compactMap { current[$0] }) }.filter { $0.items.count > 1 }
    }

    static func mostSimilarItem(to data: Data, among items: [LibraryItem], store: LibraryStore,
                                maximumDistance: Float = 0.12) async -> (item: LibraryItem, distance: Float)? {
        let root = store.libraryURL
        let match = await DuplicateScanWorker.shared.mostSimilar(
            to: data, among: sources(items.filter { !$0.isTrashed }, store: store), maximumDistance: maximumDistance)
        guard !Task.isCancelled, store.libraryURL == root, let match,
              let item = store.items.first(where: { $0.id == match.0 && !$0.isTrashed }) else { return nil }
        return (item, match.1)
    }
}

struct DuplicateScanSource: Sendable {
    let id: UUID
    let url: URL
    let createdAt: Date
}

/// Vision and file reads run on this actor, never on the UI actor.
actor DuplicateScanWorker {
    static let shared = DuplicateScanWorker()
    private var featureCache: [String: VNFeaturePrintObservation] = [:]
    private var digestCache: [String: String] = [:]

    func scan(_ sources: [DuplicateScanSource], mode: DuplicateScanMode) -> [[UUID]] {
        if mode == .exact {
            var groups: [String: [UUID]] = [:]
            for source in sources.sorted(by: { $0.createdAt < $1.createdAt }) {
                guard !Task.isCancelled else { return [] }
                if let digest = digest(source.url) { groups[digest, default: []].append(source.id) }
            }
            return groups.values.filter { $0.count > 1 }.sorted { $0.count > $1.count }
        }
        var described: [(DuplicateScanSource, VNFeaturePrintObservation?, UInt64?)] = []
        for source in sources {
            guard !Task.isCancelled else { return [] }
            described.append((source, featurePrint(url: source.url), averageHash(source.url)))
        }
        var parent = Array(described.indices)
        func root(_ value: Int) -> Int {
            var current = value
            while parent[current] != current { current = parent[current] }
            return current
        }
        for lhs in described.indices {
            guard !Task.isCancelled else { return [] }
            for rhs in described.indices where rhs > lhs {
                let similar: Bool
                if let left = described[lhs].1, let right = described[rhs].1, let value = distance(left, right) {
                    similar = value <= 0.12
                } else if let left = described[lhs].2, let right = described[rhs].2 {
                    similar = (left ^ right).nonzeroBitCount <= 6
                } else { similar = false }
                if similar { parent[root(rhs)] = root(lhs) }
            }
        }
        var groups: [Int: [DuplicateScanSource]] = [:]
        for index in described.indices { groups[root(index), default: []].append(described[index].0) }
        return groups.values.filter { $0.count > 1 }.map { $0.sorted { $0.createdAt < $1.createdAt }.map(\.id) }
            .sorted { $0.count > $1.count }
    }

    func mostSimilar(to data: Data, among sources: [DuplicateScanSource], maximumDistance: Float) -> (UUID, Float)? {
        let incomingDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        for source in sources {
            guard !Task.isCancelled else { return nil }
            if digest(source.url) == incomingDigest { return (source.id, 0) }
        }
        guard let incoming = featurePrint(data: data) else { return nil }
        var best: (UUID, Float)?
        for source in sources {
            guard !Task.isCancelled else { return nil }
            guard let existing = featurePrint(url: source.url), let value = distance(incoming, existing), value <= maximumDistance else { continue }
            if best == nil || value < best!.1 { best = (source.id, value) }
        }
        return best
    }

    private func fileKey(_ url: URL) -> String {
        let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(url.path)|\(attributes?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(attributes?.fileSize ?? 0)"
    }

    private func digest(_ url: URL) -> String? {
        let key = fileKey(url)
        if let cached = digestCache[key] { return cached }
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        do {
            while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
                guard !Task.isCancelled else { return nil }
                hasher.update(data: block)
            }
        } catch { return nil }
        let result = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if digestCache.count >= 5_000 { digestCache.removeAll(keepingCapacity: true) }
        digestCache[key] = result
        return result
    }

    private func featurePrint(url: URL) -> VNFeaturePrintObservation? {
        let key = fileKey(url)
        if let cached = featureCache[key] { return cached }
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(url: url)
        guard (try? handler.perform([request])) != nil else { return nil }
        guard let result = request.results?.first as? VNFeaturePrintObservation else { return nil }
        if featureCache.count >= 5_000 { featureCache.removeAll(keepingCapacity: true) }
        featureCache[key] = result
        return result
    }

    private func featurePrint(data: Data) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(data: data)
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results?.first as? VNFeaturePrintObservation
    }

    private func distance(_ lhs: VNFeaturePrintObservation, _ rhs: VNFeaturePrintObservation) -> Float? {
        var value: Float = 0
        guard (try? lhs.computeDistance(&value, to: rhs)) != nil else { return nil }
        return value
    }

    private func averageHash(_ url: URL) -> UInt64? {
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 64)
        guard let context = CGContext(
            data: &pixels, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        let average = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        return pixels.enumerated().reduce(UInt64(0)) { value, pair in
            pair.element >= average ? value | (UInt64(1) << UInt64(pair.offset)) : value
        }
    }
}
