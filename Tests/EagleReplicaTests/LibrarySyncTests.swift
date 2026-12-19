import Foundation
import XCTest
@testable import EagleReplica

@MainActor
final class LibrarySyncTests: XCTestCase {
    private func emptyStore(_ root: URL) throws -> LibraryStore {
        let store = LibraryStore(rootURL: root)
        try store.createLibrary(at: root.appendingPathComponent("Local"))
        return store
    }
    private var source: URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/EagleReplica/Resources/poster-1.png")
    }
    private func exchange(_ store: LibraryStore, cloud: URL, writer: String,
                          previous: LibrarySyncDisk.Result? = nil) throws -> LibrarySyncDisk.Result {
        let urls = Dictionary(uniqueKeysWithValues: store.items.compactMap { item in
            store.imageURL(for: item).map { (item.id.uuidString, $0) }
        })
        let result = try LibrarySyncDisk.exchange(indexData: store.syncSnapshot(), assetURLs: urls,
            localRoot: store.libraryURL, cloudRoot: cloud, writer: writer,
            previous: previous?.state ?? LibrarySyncState(),
            baseline: try previous.map { try LibrarySyncCodec.flatten($0.index) } ?? [:])
        try store.applySyncSnapshot(result.index)
        return result
    }

    func testTwoComputersShareOriginalAIChatAndEveryFolderType() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try emptyStore(root.appendingPathComponent("A"))
        let b = try emptyStore(root.appendingPathComponent("B"))
        let cloud = root.appendingPathComponent("Cloud")
        let folder = a.addFolder(named: "风格/拼贴")
        let reference = a.addReferenceFolder(named: "排版参考")
        let item = try a.importFile(at: source, folder: folder)
        let question = AIChatMessage(role: .user, content: "分析这张图的构图")
        a.update(item.id) {
            $0.aiTags = ["拼贴", "复古"]; $0.referenceFolder = reference
            $0.aiPrompt = "拼贴海报"; $0.aiChatMessages = [question]
        }
        let smart = a.addSmartFolder(SmartFolder(name: "复古灵感", rules: [SmartFolderRule(field: .aiTag, operation: .equals, value: "复古")]))
        a.setFavoriteStyles(["复古"])
        let a1 = try exchange(a, cloud: cloud, writer: "A")
        let b1 = try exchange(b, cloud: cloud, writer: "B")
        let received = try XCTUnwrap(b.items.first)
        XCTAssertEqual(received.id, item.id)
        XCTAssertEqual(received.machineTags, ["拼贴", "复古"])
        XCTAssertEqual(received.chatMessages.map(\.id), [question.id])
        XCTAssertEqual(received.chatMessages.map(\.content), [question.content])
        XCTAssertEqual(received.chatMessages.first!.createdAt.timeIntervalSince1970,
                       question.createdAt.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(received.referenceFolder, reference)
        XCTAssertEqual(b.folders, [folder])
        XCTAssertEqual(b.referenceFolders, [reference])
        XCTAssertEqual(b.favoriteStyles, ["复古"])
        XCTAssertEqual(b.smartFolders.first?.id, smart.id)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(b.imageURL(for: received))), try Data(contentsOf: source))

        // Offline changes affect different fields and append different messages.
        let answerA = AIChatMessage(role: .assistant, content: "A 的分析")
        let answerB = AIChatMessage(role: .user, content: "B 的追问")
        a.update(item.id) { $0.name = "A 改的标题"; $0.aiChatMessages?.append(answerA) }
        b.update(item.id) { $0.note = "B 补充的说明"; $0.aiChatMessages?.append(answerB) }
        let a2 = try exchange(a, cloud: cloud, writer: "A", previous: a1)
        let b2 = try exchange(b, cloud: cloud, writer: "B", previous: b1)
        let a3 = try exchange(a, cloud: cloud, writer: "A", previous: a2)
        XCTAssertEqual(a.items.first?.name, "A 改的标题")
        XCTAssertEqual(a.items.first?.note, "B 补充的说明")
        XCTAssertEqual(Set(a.items.first!.chatMessages.map(\.id)), [question.id, answerA.id, answerB.id])
        XCTAssertEqual(a3.state, b2.state)

        // A stale computer cannot resurrect a permanently deleted item.
        a.permanentlyDelete(item.id)
        let a4 = try exchange(a, cloud: cloud, writer: "A", previous: a3)
        let b3 = try exchange(b, cloud: cloud, writer: "B", previous: b2)
        XCTAssertTrue(b.items.isEmpty)
        XCTAssertEqual(a4.state, b3.state)
        let b4 = try exchange(b, cloud: cloud, writer: "B", previous: b3)
        XCTAssertEqual(b3.state, b4.state, "An idle sync must not generate new edits")
    }

    func testConcurrentDuplicateImportsConvergeWithoutLosingMemberships() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try emptyStore(root.appendingPathComponent("A"))
        let b = try emptyStore(root.appendingPathComponent("B"))
        let cloud = root.appendingPathComponent("Cloud")
        let fa = a.addFolder(named: "A 分类")
        let fb = b.addFolder(named: "B 分类")
        let ra = a.addReferenceFolder(named: "A 参考")
        let rb = b.addReferenceFolder(named: "B 参考")
        let ia = try a.importFile(at: source, folder: fa)
        let ib = try b.importFile(at: source, folder: fb)
        a.update(ia.id) { $0.referenceFolder = ra; $0.tags = ["人工"] }
        b.update(ib.id) { $0.referenceFolder = rb; $0.aiTags = ["复古"] }
        let a1 = try exchange(a, cloud: cloud, writer: "A")
        let b1 = try exchange(b, cloud: cloud, writer: "B")
        let b2 = try exchange(b, cloud: cloud, writer: "B", previous: b1)
        let a2 = try exchange(a, cloud: cloud, writer: "A", previous: a1)
        XCTAssertEqual(a.items.count, 1)
        XCTAssertEqual(b.items.count, 1)
        XCTAssertEqual(a.items.first?.id, b.items.first?.id)
        XCTAssertEqual(Set(a.items.first!.allFolders), [fa, fb])
        XCTAssertEqual(Set(a.items.first!.allReferenceFolders), [ra, rb])
        XCTAssertEqual(a.items.first?.tags, ["人工"])
        XCTAssertEqual(a.items.first?.machineTags, ["复古"])
        XCTAssertEqual(a2.state, b2.state)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cloud.appendingPathComponent("assets").path).count, 1)
    }

    func testMissingCloudAssetDoesNotReplaceLocalIndex() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try emptyStore(root.appendingPathComponent("A"))
        let b = try emptyStore(root.appendingPathComponent("B"))
        let cloud = root.appendingPathComponent("Cloud")
        _ = try a.importFile(at: source, folder: "")
        _ = try exchange(a, cloud: cloud, writer: "A")
        let before = try b.syncSnapshot()
        let asset = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: cloud.appendingPathComponent("assets"), includingPropertiesForKeys: nil).first)
        try FileManager.default.removeItem(at: asset)
        XCTAssertThrowsError(try exchange(b, cloud: cloud, writer: "B"))
        XCTAssertEqual(try b.syncSnapshot(), before)
    }

    func testDefaultImportReusesBytesAndBackgroundScanFindsLegacyDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let first = try store.importFile(at: source, folder: "A")
        let second = try store.importFile(at: source, folder: "B")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(Set(store.items.first!.allFolders), ["A", "B"])
        let kept = try store.importFile(at: source, folder: "C", allowDuplicate: true)
        XCTAssertEqual(store.checkExactDuplicates(), 0, "Respect an explicit keep-both decision")
        store.update(kept.id) { $0.keepDuplicate = nil }
        let monitor = ExactDuplicateMonitor()
        let matches = await monitor.scan(store.items.compactMap { item in store.imageURL(for: item).map { (item.id, $0) } })
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(store.checkExactDuplicates(), 1)
        XCTAssertEqual(Set(store.items.first!.allFolders), ["A", "B", "C"])
        XCTAssertEqual(LibraryStore(rootURL: store.libraryURL).items.count, 1)
    }

    func testOldDefaultModelMigratesWithoutChangingCustomModel() {
        let name = "eagle-model-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("deepseek-v4-flash-vision", forKey: "EagleReplica.ai.model")
        XCTAssertEqual(AISettingsStore(defaults: defaults, readsKeychain: false).configuration.model, "deepseek-v4-flash-vision-exp")
        defaults.set("my-custom-vision", forKey: "EagleReplica.ai.model")
        XCTAssertEqual(AISettingsStore(defaults: defaults, readsKeychain: false).configuration.model, "my-custom-vision")
    }

    func testMigratedLibraryDefersRepeatedDuplicateScanUntilAfterOpening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        _ = try store.importFile(at: source, folder: "A")
        let duplicate = try store.importFile(at: source, folder: "B", allowDuplicate: true)
        store.update(duplicate.id) { $0.keepDuplicate = nil }
        let reopened = LibraryStore(rootURL: store.libraryURL)
        XCTAssertEqual(reopened.items.count, 2, "Opening a migrated library must not synchronously rescan original files")
        XCTAssertEqual(reopened.checkExactDuplicates(), 1, "Explicit/background duplicate handling remains available")
        XCTAssertEqual(Set(reopened.items.first!.allFolders), ["A", "B"])
    }

    func testDeletingKeptDuplicateNeverRemovesSharedOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root.appendingPathComponent("A"))
        let first = try store.importFile(at: source, folder: "A")
        let kept = try store.importFile(at: source, folder: "B", allowDuplicate: true)
        _ = try exchange(store, cloud: root.appendingPathComponent("Cloud"), writer: "A")
        XCTAssertEqual(store.items.count, 2)
        store.permanentlyDelete(first.id)
        let survivor = try XCTUnwrap(store.items.first { $0.id == kept.id })
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.imageURL(for: survivor))), try Data(contentsOf: source))
    }

    func testAIStyleFolderIdentityIsStableAcrossComputersAndReloads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = LibraryStore(rootURL: root.appendingPathComponent("A"))
        let b = LibraryStore(rootURL: root.appendingPathComponent("B"))
        for store in [a, b] {
            for item in store.items { store.update(item.id) { $0.aiTags = ["复古"] } }
            store.rebuildAISmartFolders()
        }
        XCTAssertEqual(a.smartFolders, b.smartFolders)
        let before = a.smartFolders
        a.reloadLibrary()
        XCTAssertEqual(a.smartFolders, before)
    }
}

extension LibrarySyncTests {
    func testOneHundredIdleExchangesIncludingRestartDoNotRewriteIndexOrBackups() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var store = try emptyStore(root.appendingPathComponent("A"))
        let cloud = root.appendingPathComponent("Cloud")
        for name in ["Zulu", "Alice", "Beta"] { _ = store.addFolder(named: name) }
        let asset = try store.importFile(at: source, folder: "Zulu")
        let time = Date()
        store.update(asset.id) {
            $0.aiChatMessages = [AIChatMessage(role: .user, content: "A", createdAt: time),
                                 AIChatMessage(role: .assistant, content: "B", createdAt: time)]
        }
        var state = try exchange(store, cloud: cloud, writer: "A")
        let backups = LibraryBackups(root: store.libraryURL)
        let initial = try backups.usage().history.map(\.id)
        let file = store.libraryURL.appendingPathComponent("index.json")
        let original = try Data(contentsOf: file)
        let wire = try LibrarySyncCodec.expand(LibrarySyncCodec.flatten(original))
        try store.applySyncSnapshot(wire)
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        for round in 0..<100 {
            if round == 50 { store = LibraryStore(rootURL: store.libraryURL) }
            let revision = store.saveRevision
            let next = try exchange(store, cloud: cloud, writer: "A", previous: state)
            XCTAssertEqual(next.state, state.state)
            XCTAssertFalse(next.needsApply)
            XCTAssertEqual(store.saveRevision, revision)
            state = next
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber, inode)
        XCTAssertEqual(try backups.usage().history.map(\.id), initial)
    }

    func testRestoreProtectsPreviousIndexAndRefusesMissingOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let asset = try store.importFile(at: source, folder: "")
        let backups = LibraryBackups(root: store.libraryURL)
        let old = try store.syncSnapshot()
        try backups.save(old)
        let entry = try XCTUnwrap(backups.usage().history.first { try backups.read($0) == old })
        store.update(asset.id) { $0.note = "keep this version" }
        let modified = try store.syncSnapshot()
        try await store.restoreBackup(entry)
        XCTAssertEqual(try store.syncSnapshot(), old)
        let safe = try XCTUnwrap(backups.usage().history.first(where: \.isProtected))
        XCTAssertEqual(try backups.read(safe), modified)
        try FileManager.default.removeItem(at: XCTUnwrap(store.imageURL(for: asset)))
        do { try await store.restoreBackup(safe); XCTFail("Missing original") } catch {}
        XCTAssertEqual(try store.syncSnapshot(), old)
    }

    func testManagedRetentionAndCanonicalDeduplication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backups = LibraryBackups(root: root)
        let first = Data(#"{"items":[],"folders":[]}"#.utf8)
        try backups.save(first)
        try backups.save(Data(#"{ "folders": [], "items": [], "lastSelection": null }"#.utf8))
        XCTAssertEqual(try backups.usage().history.count, 1)
        try backups.save(first, protected: true)
        for n in 0..<36 {
            try backups.save(LibrarySyncCodec.encode(["items": [], "folders": ["V\(n)"]]))
        }
        let versions = try backups.usage().history
        XCTAssertEqual(versions.count, 31)
        XCTAssertEqual(versions.filter(\.isProtected).count, 1)
        try backups.prune(byteLimit: 55)
        XCTAssertEqual(try backups.usage().history.count, 2)
        try backups.prune(now: Date().addingTimeInterval(31 * 86400))
        XCTAssertEqual(try backups.usage().history.count, 1)
        XCTAssertEqual(try backups.read(XCTUnwrap(backups.usage().history.first)), first)
    }

    func testLegacyCleanupPreservesNewestReferencedCorruptAndDistinctVersions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let backups = LibraryBackups(root: store.libraryURL)
        let dir = store.libraryURL.appendingPathComponent("sync-backups")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(_ data: Data, age: Double) throws -> URL {
            let url = dir.appendingPathComponent(UUID().uuidString + ".json")
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        let data = try store.syncSnapshot()
        let newest = try write(data, age: 0)
        let duplicate = try write(data, age: 3)
        let referred = try write(data, age: 5)
        try Data(referred.lastPathComponent.utf8).write(to: store.libraryURL.appendingPathComponent("references.json"))
        let other = try write(data + Data(" ".utf8), age: 80 * 86400)
        let bad1 = try write(Data("bad".utf8), age: 3)
        let bad2 = try write(Data("bad".utf8), age: 2)
        let removed = try await backups.deduplicate(store: store)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicate.path))
        for url in [newest, referred, other, bad1, bad2] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
        let again = try await backups.deduplicate(store: store)
        XCTAssertEqual(again, 0)
    }
}

extension LibrarySyncTests {
    func testImplicitFolderOrderIsIdleAfterReconnect() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let cloud = root.appendingPathComponent("Cloud")
        _ = store.addReferenceFolder(named: "Offline")
        let data = try store.syncSnapshot()
        let baseline = try LibrarySyncCodec.flatten(data)
        var state = LibrarySyncState()
        state.record(baseline, comparedTo: [:], writer: "A")
        // Another writer kept the folder but last wrote an empty order list.
        state.entries["referenceFoldersOrder"]?.value = Data("[]".utf8)
        let result = try LibrarySyncDisk.exchange(indexData: data, assetURLs: [:], localRoot: store.libraryURL,
                                                   cloudRoot: cloud, writer: "A", previous: state, baseline: baseline)
        XCTAssertFalse(result.needsApply)
        XCTAssertEqual(result.state, state)
        XCTAssertEqual(try LibrarySyncCodec.flatten(result.index), baseline)
    }

    func testConflictingEditProtectsLocalIndexAndDoesNotNotifyAnotherSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try emptyStore(root.appendingPathComponent("a"))
        let b = try emptyStore(root.appendingPathComponent("b"))
        let cloud = root.appendingPathComponent("Cloud")
        let folder = a.addFolder(named: "Shared")
        let a1 = try exchange(a, cloud: cloud, writer: "A")
        let b1 = try exchange(b, cloud: cloud, writer: "B")
        a.updateFolderNote(folder, note: "Offline A")
        b.updateFolderNote(folder, note: "Offline B")
        _ = try exchange(b, cloud: cloud, writer: "B", previous: b1)
        let before = try a.syncSnapshot()
        let result = try LibrarySyncDisk.exchange(indexData: before, assetURLs: [:], localRoot: a.libraryURL,
                                                   cloudRoot: cloud, writer: "A", previous: a1.state,
                                                   baseline: LibrarySyncCodec.flatten(a1.index))
        XCTAssertTrue(result.conflict)
        XCTAssertTrue(result.needsApply)
        let observer = NotificationCenter.default.addObserver(forName: .libraryDidSave, object: a, queue: nil) { _ in
            XCTFail("Applying remote data must not schedule itself again")
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try a.applySyncSnapshot(result.index, conflict: result.conflict)
        XCTAssertEqual(a.folderDetails.first?.note, "Offline B")
        let backups = LibraryBackups(root: a.libraryURL)
        let safe = try XCTUnwrap(backups.usage().history.first(where: \.isProtected))
        XCTAssertEqual(try backups.read(safe), before)
    }

    func testUnreadableIndexIsNeverReplacedWithExamplesOrRemoteChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("index.json")
        let bad = Data("{".utf8)
        try bad.write(to: file)
        let store = LibraryStore(rootURL: root)
        XCTAssertTrue(store.indexUnavailable)
        XCTAssertTrue(store.items.isEmpty)
        _ = store.addFolder(named: "Do not replace")
        XCTAssertThrowsError(try store.applySyncSnapshot(Data(#"{"items":[],"folders":[]}"#.utf8)))
        XCTAssertEqual(try Data(contentsOf: file), bad)
    }

    func testLinkedBackupDirectoryIsNeverFollowed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let external = root.appendingPathComponent("unrelated")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("sync-backups"), withDestinationURL: external)
        let backups = LibraryBackups(root: root)
        XCTAssertThrowsError(try backups.save(Data(#"{"items":[],"folders":[]}"#.utf8)))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: external.path).isEmpty)
    }
}

extension LibrarySyncTests {
    func testControllerRetriesAnUnavailablePeerWithoutTouchingIndexOrCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let cloud = root.appendingPathComponent("LocalPeer", isDirectory: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let saved = store.libraryURL.appendingPathComponent(".icloud-connection")
        try cloud.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            .write(to: saved)
        let controller = LibrarySyncController()
        let cache = store.libraryURL.appendingPathComponent(".icloud-state")
        let index = store.libraryURL.appendingPathComponent("index.json")
        let backups = LibraryBackups(root: store.libraryURL)
        func waitForFinish() async throws {
            for _ in 0..<400 {
                if !controller.isSyncing { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTFail("Timed out waiting for temporary shared directory")
        }
        let initial = try Data(contentsOf: index)
        controller.start(store: store)
        controller.start(store: store)
        try await waitForFinish()
        let synced = try XCTUnwrap(controller.lastSync)
        let fileNumber = try FileManager.default.attributesOfItem(atPath: cache.path)[.systemFileNumber] as? NSNumber
        let placeholder = cloud.appendingPathComponent("devices/.peer.json.icloud")
        try Data().write(to: placeholder)
        controller.syncNow()
        try await waitForFinish()
        XCTAssertEqual(controller.lastSync, synced)
        XCTAssertTrue(controller.status.contains("等待"))
        try FileManager.default.removeItem(at: placeholder)
        controller.libraryDidChange()
        try await waitForFinish()
        XCTAssertGreaterThan(try XCTUnwrap(controller.lastSync), synced)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: cache.path)[.systemFileNumber] as? NSNumber, fileNumber)
        XCTAssertTrue(try backups.usage().history.isEmpty)
        XCTAssertEqual(try Data(contentsOf: index), initial)
        controller.disconnect()
    }

    func testUserEditCapturesPreviousIndexAndNavigationDoesNot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try emptyStore(root)
        let backups = LibraryBackups(root: store.libraryURL)
        store.rememberSelection(.section(.trash))
        XCTAssertTrue(try backups.usage().history.isEmpty)
        let before = try store.syncSnapshot()
        _ = store.addFolder(named: "New")
        let first = try XCTUnwrap(backups.usage().history.first)
        XCTAssertEqual(try backups.read(first), before)
        store.reloadLibrary()
        store.rebuildAISmartFolders()
        XCTAssertEqual(try backups.usage().history.map(\.id), [first.id])
    }
}
