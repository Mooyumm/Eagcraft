import XCTest
@testable import EagleReplica

final class ColorRecommendationTests: XCTestCase {
    private let red = PairingColor([200, 45, 40])!
    private let blue = PairingColor([30, 80, 190])!
    private let cream = PairingColor([240, 230, 210])!

    private func record(_ colors: [(PairingColor, Double)]) -> ColorPaletteRecord {
        ColorPaletteRecord(id: UUID(), palette: colors.map { AssetPaletteColor(color: $0.0.components, ratio: $0.1) })
    }

    func testOnlyPhotosWithBothColorsAreEvidence() throws {
        let pair = record([(red, 0.5), (blue, 0.4)])
        let baseOnly = record([(red, 0.9)])
        let companionOnly = record([(blue, 0.9)])
        let result = ColorRecommendationEngine.recommend(base: red, records: [pair, baseOnly, companionOnly])
        XCTAssertEqual(result.matchedPhotoCount, 2)
        let recommendation = try XCTUnwrap(result.recommendations.first)
        XCTAssertEqual(recommendation.color, blue)
        XCTAssertEqual(recommendation.evidence.map(\.id), [pair.id])
        XCTAssertEqual(recommendation.evidence.first?.base, red)
    }

    func testNearbyColorsClusterWithoutCountingOnePhotoTwice() throws {
        let nearbyBlue = PairingColor([35, 85, 195])!
        let pair = record([(red, 0.5), (blue, 0.2), (nearbyBlue, 0.1)])
        let another = record([(PairingColor([205, 50, 45])!, 0.5), (nearbyBlue, 0.3)])
        let result = ColorRecommendationEngine.recommend(base: red, records: [pair, another])
        XCTAssertEqual(result.recommendations.count, 1)
        XCTAssertEqual(result.recommendations.first?.evidence.count, 2)
        for evidence in try XCTUnwrap(result.recommendations.first).evidence {
            XCTAssertLessThanOrEqual(evidence.base.distance(to: red), ColorRecommendationEngine.matchDistance)
        }
    }

    func testNoInventedComplementsAndNoNearlyIdenticalCompanions() {
        let monochrome = record([(red, 0.5), (PairingColor([210, 50, 45])!, 0.4)])
        XCTAssertTrue(ColorRecommendationEngine.recommend(base: red, records: [monochrome]).recommendations.isEmpty)
        XCTAssertTrue(ColorRecommendationEngine.recommend(base: cream, records: [monochrome]).recommendations.isEmpty)
        XCTAssertTrue(ColorRecommendationEngine.recommend(base: red, records: []).recommendations.isEmpty)
    }

    func testMalformedAndTinySwatchesCannotProduceRecommendations() {
        let invalid = ColorPaletteRecord(id: UUID(), palette: [
            AssetPaletteColor(color: red.components, ratio: 0.7),
            AssetPaletteColor(color: blue.components, ratio: .nan),
            AssetPaletteColor(color: cream.components, ratio: .infinity),
            AssetPaletteColor(color: [900, 20, 10], ratio: 0.2),
            AssetPaletteColor(color: [], ratio: 0.3),
            AssetPaletteColor(color: blue.components, ratio: 0.001)
        ])
        XCTAssertTrue(ColorRecommendationEngine.recommend(base: red, records: [invalid]).recommendations.isEmpty)
    }

    func testPercentagePalettesAndStableRanking() {
        let a = record([(red, 50), (blue, 40)])
        let b = record([(red, 0.5), (blue, 0.4)])
        let c = record([(red, 0.1), (cream, 0.02)])
        let result = ColorRecommendationEngine.recommend(base: red, records: [a, b, c])
        let reversed = ColorRecommendationEngine.recommend(base: red, records: [c, b, a])
        XCTAssertEqual(result.recommendations.first?.color, blue)
        XCTAssertEqual(result.recommendations.first?.evidence.count, 2)
        XCTAssertEqual(result.recommendations.map(\.id), reversed.recommendations.map(\.id))
        XCTAssertEqual(result.suggestedColors, reversed.suggestedColors)
    }

    func testHexValidation() {
        XCTAssertEqual(PairingColor(hex: " c82d28\n"), red)
        XCTAssertEqual(PairingColor(hex: "#C82D28"), red)
        for value in ["#FFF", "#FF000000", "#ZZ0000", "-00001", "", "#12345G"] {
            XCTAssertNil(PairingColor(hex: value))
        }
    }

    func testRecommendationRatingsShareOneScaleAcrossCategories() throws {
        let result = ColorRecommendationEngine.recommend(base: red, records: [
            record([(red, 0.5), (blue, 0.4)]), record([(red, 0.1), (cream, 0.02)])
        ])
        let strongest = try XCTUnwrap(result.recommendations.first)
        let weaker = try XCTUnwrap(result.recommendations.last)
        XCTAssertEqual(result.recommendationRating(for: strongest), 80)
        XCTAssertLessThan(result.recommendationRating(for: weaker), 80)
        XCTAssertGreaterThan(result.recommendationRating(for: weaker), 0)
        XCTAssertEqual(ColorRecommendationResult().recommendationRating(for: strongest), 0)
    }

    func testPhotoPaletteKeepsMinorColorsAndRemovesInvalidDuplicates() {
        let palette = [AssetPaletteColor(color: red.components, ratio: 0.7),
            AssetPaletteColor(color: blue.components, ratio: 0.001),
            AssetPaletteColor(color: red.components, ratio: 0.2),
            AssetPaletteColor(color: [], ratio: 0.1)]
        XCTAssertEqual(ColorRecommendationEngine.photoColors(palette), [red, blue])
    }

    func testVotesChangeScoreAreReversibleAndDoNotConflict() throws {
        let result = ColorRecommendationEngine.recommend(base: red, records: [record([(red, 0.5), (blue, 0.4)])])
        let recommendation = try XCTUnwrap(result.recommendations.first)
        var feedback = ColorPairFeedback(base: red, companion: blue)
        XCTAssertEqual(feedback.id, ColorPairFeedback.key(blue, red))
        func score() -> Int { result.rating(for: recommendation, base: red, feedback: [feedback]).total }
        XCTAssertEqual(score(), 80)
        feedback.toggle(.like); XCTAssertEqual(score(), 88)
        feedback.toggle(.like); XCTAssertEqual(score(), 80)
        feedback.toggle(.favorite); XCTAssertEqual(score(), 96)
        feedback.toggle(.like); XCTAssertEqual(score(), 100)
        feedback.toggle(.dislike); XCTAssertEqual(score(), 56)
        XCTAssertFalse(feedback.preference.favorite)
        feedback.toggle(.dislike); XCTAssertEqual(score(), 80)
        feedback.toggle(.dislike); feedback.toggle(.favorite)
        XCTAssertEqual(feedback.preference.vote, 0)
        XCTAssertEqual(score(), 96)
    }

    func testRelatedPreferencesAreSmallAndDistantPairsHaveNoEffect() throws {
        let result = ColorRecommendationEngine.recommend(base: red, records: [record([(red, 0.5), (blue, 0.4)])])
        let recommendation = try XCTUnwrap(result.recommendations.first)
        var near = ColorPairFeedback(base: PairingColor([201, 46, 41])!, companion: blue)
        near.toggle(.dislike)
        let adjusted = result.rating(for: recommendation, base: red, feedback: [near])
        XCTAssertEqual(adjusted.personal, 0)
        XCTAssertLessThan(adjusted.related, 0)
        XCTAssertGreaterThanOrEqual(adjusted.related, -6)
        var distant = ColorPairFeedback(base: cream, companion: blue)
        distant.toggle(.favorite)
        XCTAssertEqual(result.rating(for: recommendation, base: red, feedback: [distant]).total, 80)
        near.toggle(.dislike)
        XCTAssertEqual(result.rating(for: recommendation, base: red, feedback: [near]).total, 80)
    }
}

@MainActor
final class ColorPaletteBackfillTests: XCTestCase {
    func testColorFeedbackPersistsAndSurvivesSyncRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ColorFeedback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let red = PairingColor([200, 45, 40])!, blue = PairingColor([30, 80, 190])!
        store.toggleColorFeedback(base: red, companion: blue, action: .favorite)
        store.toggleColorFeedback(base: red, companion: blue, action: .like)
        let reopened = LibraryStore(rootURL: root)
        XCTAssertEqual(reopened.colorPairFeedback.first?.adjustment, 24)
        let flat = try LibrarySyncCodec.flatten(store.syncSnapshot())
        let expanded = try LibrarySyncCodec.expand(flat)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LibraryIndex.self, from: expanded)
        XCTAssertEqual(decoded.colorPairFeedback?.first?.preference.vote, 1)
        XCTAssertEqual(decoded.colorPairFeedback?.first?.preference.favorite, true)
        store.toggleColorFeedback(base: blue, companion: red, action: .dislike)
        XCTAssertEqual(store.colorPairFeedback.count, 1)
        XCTAssertEqual(store.colorPairFeedback.first?.adjustment, -24)
        store.toggleColorFeedback(base: red, companion: blue, action: .dislike)
        XCTAssertEqual(LibraryStore(rootURL: root).colorPairFeedback.first?.adjustment, 0)
    }

    func testBackfillPersistsAndSkipsTrash() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PaletteBackfill-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let active = try XCTUnwrap(store.items.first)
        let trashed = try XCTUnwrap(store.items.last)
        store.update(active.id) { $0.palette = nil }
        store.update(trashed.id) { $0.palette = nil; $0.isTrashed = true }
        var progress = 0
        let failures = await store.backfillRecommendationPalettes { completed, _ in progress = completed }
        XCTAssertEqual(failures, 0)
        XCTAssertGreaterThan(progress, 0)
        XCTAssertFalse(try XCTUnwrap(store.items.first { $0.id == active.id }?.palette).isEmpty)
        XCTAssertNil(store.items.first { $0.id == trashed.id }?.palette)
        let reopened = LibraryStore(rootURL: root)
        XCTAssertFalse(try XCTUnwrap(reopened.items.first { $0.id == active.id }?.palette).isEmpty)
        XCTAssertFalse(store.visibleItems(for: .section(.colorRecommendations), searchText: "", filter: .all, sort: .addedNewest).contains { $0.id == trashed.id })
    }
}
