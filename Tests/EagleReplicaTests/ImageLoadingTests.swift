import XCTest
import ImageIO
@testable import EagleReplica

final class ImageLoadingTests: XCTestCase {
    private var source: URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/EagleReplica/Resources/poster-1.png")
    }

    func testConcurrentLoadsReuseDecodedPixelsAndDownsample() async throws {
        let loader = AssetImageLoader()
        let request = AssetImageRequest(urls: [source], revision: .distantPast, maximumPixelSize: 128)
        let start = ContinuousClock.now
        async let a = loader.image(for: request)
        async let b = loader.image(for: request)
        let (first, second) = await (a, b)
        let image = try XCTUnwrap(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(max(image.image.width, image.image.height), 128)
        let cold = start.duration(to: .now)
        let warmStart = ContinuousClock.now
        for _ in 0..<100 { _ = await loader.image(for: request) }
        let count = await loader.decodeCount
        XCTAssertEqual(count, 1, "Scrolling and selection reuse decoded pixels")
        print("Image decode cold: \(cold); 100 cache reads: \(warmStart.duration(to: .now))")
    }

    func testMissingThumbnailFallsBackAndNewRevisionReloads() async throws {
        let loader = AssetImageLoader()
        let urls = [source.appendingPathExtension("missing"), source]
        let first = await loader.image(for: AssetImageRequest(urls: urls, revision: .distantPast, maximumPixelSize: 64))
        XCTAssertNotNil(first)
        let second = await loader.image(for: AssetImageRequest(urls: urls, revision: .distantFuture, maximumPixelSize: 64))
        XCTAssertNotNil(second)
        XCTAssertFalse(first === second)
        let count = await loader.decodeCount
        XCTAssertEqual(count, 2)
    }

    func testMissingFileCannotReturnAnotherLibrarysImage() async {
        let loader = AssetImageLoader()
        _ = await loader.image(for: AssetImageRequest(urls: [source], revision: .distantPast, maximumPixelSize: 64))
        let missing = await loader.image(for: AssetImageRequest(urls: [source.appendingPathExtension("missing")], revision: .distantPast, maximumPixelSize: 64))
        XCTAssertNil(missing)
    }

    func testAIEncodingRunsWithoutAppKitFocusAndProducesBoundedJPEG() async throws {
        let url = source
        let data = try await Task.detached { try AITaggingService.compactJPEG(from: url) }.value
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertLessThanOrEqual(properties[kCGImagePropertyPixelWidth] as? Int ?? Int.max, 1280)
        XCTAssertLessThanOrEqual(properties[kCGImagePropertyPixelHeight] as? Int ?? Int.max, 1280)
    }
}
