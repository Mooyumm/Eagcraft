import AppKit
import XCTest
@testable import EagleReplica

@MainActor
final class BrowserCollectionTests: XCTestCase {
    private func message(chooseFolder: Bool = false) -> [String: Any] {
        ["type": "collectImage", "imageURL": "https://example.test/photo.png",
         "sourceURL": "https://example.test/article", "pageTitle": "来源页",
         "suggestedName": "右键采集", "sessionID": UUID().uuidString,
         "timestamp": Date().timeIntervalSince1970 * 1000, "chooseFolder": chooseFolder]
    }

    private func imageData() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 24,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        for y in 0..<24 {
            for x in 0..<24 { bitmap.setColor(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1), atX: x, y: y) }
        }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testRejectsStaleMalformedAndNonWebRequests() {
        let valid = message()
        XCTAssertNotNil(BrowserCollectionRequest(message: valid))
        for (key, value) in [("imageURL", "file:///tmp/image.png" as Any),
                             ("imageURL", "https:" as Any),
                             ("sessionID", "" as Any),
                             ("timestamp", 0 as Any),
                             ("timestamp", Double.nan as Any),
                             ("chooseFolder", "yes" as Any)] {
            var invalid = valid
            invalid[key] = value
            XCTAssertNil(BrowserCollectionRequest(message: invalid), key)
        }
    }

    func testDismissingDuringBackgroundReviewDoesNotImport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let count = store.items.count
        let importer = CollectorImportCoordinator(store: store, presentsPanel: false)
        importer.importImageData(try imageData(), folder: "", metadata: nil)
        importer.dismiss()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.items.count, count)
        XCTAssertTrue(importer.canBeginCollection)
    }

    func testDefaultCollectionImportsIntoUnclassifiedAndPersistsSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try imageData()
        let store = LibraryStore(rootURL: root, remoteImageLoader: { request in
            (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                   headerFields: ["Content-Type": "image/png"])!)
        })
        let importer = CollectorImportCoordinator(store: store, presentsPanel: false)
        defer { importer.dismiss() }
        let count = store.items.count
        XCTAssertTrue(importer.beginBrowserCollection(try XCTUnwrap(BrowserCollectionRequest(message: message()))))
        XCTAssertFalse(importer.beginBrowserCollection(try XCTUnwrap(BrowserCollectionRequest(message: message()))))
        for _ in 0..<60 {
            if case .success = importer.phase { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .success(_, let destination) = importer.phase else { return XCTFail("\(importer.phase)") }
        XCTAssertEqual(destination, "未分类")
        XCTAssertEqual(store.items.count, count + 1)
        let item = try XCTUnwrap(store.items.first { $0.name == "右键采集" })
        XCTAssertTrue(item.allFolders.isEmpty)
        XCTAssertEqual(item.sourceURL, "https://example.test/article")
        let reopened = LibraryStore(rootURL: root)
        XCTAssertNotNil(reopened.items.first { $0.id == item.id })
        XCTAssertNotNil(reopened.imageURL(for: item))
    }

    func testFolderSelectionWaitsCanCancelAndImportsOnlyIntoChosenFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let folder = store.addFolder(named: "右键目标")
        let importer = CollectorImportCoordinator(store: store, presentsPanel: false)
        defer { importer.dismiss() }
        let request = try XCTUnwrap(BrowserCollectionRequest(message: message(chooseFolder: true)))
        let count = store.items.count
        XCTAssertTrue(importer.beginBrowserCollection(request))
        XCTAssertEqual(store.items.count, count)
        XCTAssertFalse(importer.beginBrowserCollection(request))
        importer.chooseFolder("已删除的文件夹")
        XCTAssertEqual(store.items.count, count)
        importer.dismiss()
        XCTAssertTrue(importer.canBeginCollection)
        XCTAssertEqual(store.items.count, count)
        XCTAssertTrue(importer.beginBrowserCollection(request))
        BrowserPayloadCache.shared.store(try imageData(), sessionID: request.metadata.sessionID!, mimeType: "image/png")
        importer.chooseFolder(folder)
        for _ in 0..<60 {
            if case .success = importer.phase { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .success(_, let destination) = importer.phase else { return XCTFail("\(importer.phase)") }
        XCTAssertEqual(destination, folder)
        let item = try XCTUnwrap(store.items.first { $0.name == "右键采集" })
        XCTAssertEqual(item.allFolders, [folder])
        XCTAssertEqual(store.items.count, count + 1)
        XCTAssertNil(BrowserPayloadCache.shared.payload(for: request.metadata.sessionID!))
    }
}
