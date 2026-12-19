import Foundation

/// Small, immutable palette snapshots keep ranking independent of image decoding and the UI.
nonisolated struct ColorPaletteRecord: Hashable, Sendable {
    let id: UUID
    let palette: [AssetPaletteColor]
}

nonisolated struct PairingColor: Hashable, Sendable, Identifiable {
    let red: Int
    let green: Int
    let blue: Int
    var id: String { hex }
    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    var components: [Int] { [red, green, blue] }
    var isNeutral: Bool { components.max()! - components.min()! < 32 }

    init?(_ components: [Int]) {
        guard components.count == 3, components.allSatisfy({ (0...255).contains($0) }) else { return nil }
        red = components[0]; green = components[1]; blue = components[2]
    }

    init?(hex: String) {
        let text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.count == 6, digits.allSatisfy({ $0.isHexDigit }),
              let value = UInt32(digits, radix: 16) else { return nil }
        red = Int((value >> 16) & 255); green = Int((value >> 8) & 255); blue = Int(value & 255)
    }

    func distance(to other: Self) -> Double {
        let r = Double(red - other.red), g = Double(green - other.green), b = Double(blue - other.blue)
        return sqrt((r * r + g * g + b * b) / (3 * 255 * 255))
    }
}

nonisolated struct ColorPairEvidence: Identifiable, Sendable {
    let id: UUID
    let base: PairingColor
    let companion: PairingColor
    let score: Double
}

nonisolated struct ColorRecommendation: Identifiable, Sendable {
    let color: PairingColor
    let evidence: [ColorPairEvidence]
    var id: String { color.hex }
    var score: Double { evidence.reduce(0) { $0 + $1.score } }
}

nonisolated enum ColorFeedbackAction { case like, dislike, favorite }

nonisolated struct ColorPairFeedback: Codable, Hashable, Identifiable, Sendable {
    struct Preference: Codable, Hashable, Sendable {
        var vote = 0
        var favorite = false
    }
    let id: String
    let firstHex: String
    let secondHex: String
    var preference = Preference()
    var updatedAt = Date()

    init(base: PairingColor, companion: PairingColor) {
        let hexes = [base.hex, companion.hex].sorted()
        firstHex = hexes[0]; secondHex = hexes[1]
        id = hexes.joined(separator: "_")
    }

    static func key(_ base: PairingColor, _ companion: PairingColor) -> String {
        [base.hex, companion.hex].sorted().joined(separator: "_")
    }

    var adjustment: Int {
        if preference.vote < 0 { return -24 }
        return (preference.vote > 0 ? 8 : 0) + (preference.favorite ? 16 : 0)
    }

    mutating func toggle(_ action: ColorFeedbackAction) {
        switch action {
        case .like: preference.vote = preference.vote == 1 ? 0 : 1
        case .dislike:
            preference.vote = preference.vote == -1 ? 0 : -1
            if preference.vote == -1 { preference.favorite = false }
        case .favorite:
            preference.favorite.toggle()
            if preference.favorite && preference.vote == -1 { preference.vote = 0 }
        }
        updatedAt = Date()
    }
}

nonisolated struct ColorRecommendationRating: Sendable {
    let matching: Int
    let personal: Int
    let related: Int
    var total: Int { min(100, max(0, matching + personal + related)) }
    var explanation: String {
        "照片匹配 \(matching)/80 · 本组反馈 \(personal >= 0 ? "+" : "")\(personal) · 相近偏好 \(related >= 0 ? "+" : "")\(related)；点赞 +8，喜欢 +16，点踩 −24。再次点击撤销。"
    }
}

nonisolated struct ColorRecommendationResult: Sendable {
    var recommendations: [ColorRecommendation] = []
    var matchedPhotoCount = 0
    var indexedPhotoCount = 0
    var suggestedColors: [PairingColor] = []

    /// Relative to the strongest recommendation for this base, before category filtering.
    func recommendationRating(for recommendation: ColorRecommendation) -> Int {
        let strongest = recommendations.map(\.score).filter { $0.isFinite }.max() ?? 0
        guard strongest > 0, recommendation.score.isFinite else { return 0 }
        return Int((min(1, max(0, recommendation.score / strongest)) * 80).rounded())
    }

    func rating(for recommendation: ColorRecommendation, base: PairingColor,
                feedback: [ColorPairFeedback]) -> ColorRecommendationRating {
        let key = ColorPairFeedback.key(base, recommendation.color)
        let exact = feedback.first { $0.id == key }
        var relatedWeight = 0.0
        var relatedSum = 0.0
        for entry in feedback where entry.id != key && entry.adjustment != 0 {
            guard let first = PairingColor(hex: entry.firstHex), let second = PairingColor(hex: entry.secondHex) else { continue }
            let distance = min(max(base.distance(to: first), recommendation.color.distance(to: second)),
                               max(base.distance(to: second), recommendation.color.distance(to: first)))
            guard distance < 0.14 else { continue }
            let weight = pow(1 - distance / 0.14, 2)
            relatedSum += Double(entry.adjustment) / 4 * weight
            relatedWeight += weight
        }
        // Nearby feedback is deliberately weaker; repeated entries cannot accumulate unbounded boosts.
        let related = Int(min(6, max(-6, relatedSum / max(1, relatedWeight))).rounded())
        return ColorRecommendationRating(matching: recommendationRating(for: recommendation),
            personal: exact?.adjustment ?? 0, related: related)
    }
}

nonisolated enum ColorRecommendationEngine {
    // A normalized RGB distance; the UI explicitly describes results as nearby colors.
    static let matchDistance = 0.18
    static let clusterDistance = 0.12
    static let minimumSeparation = 0.20

    static func photoColors(_ palette: [AssetPaletteColor]) -> [PairingColor] {
        var seen: Set<PairingColor> = []
        return palette.compactMap { swatch in
            guard let color = PairingColor(swatch.color), seen.insert(color).inserted else { return nil }
            return color
        }
    }

    private struct Swatch: Sendable {
        let color: PairingColor
        let weight: Double
    }

    private static func swatches(_ record: ColorPaletteRecord) -> [Swatch] {
        record.palette.compactMap { entry in
            guard let color = PairingColor(entry.color), entry.ratio.isFinite, entry.ratio > 0 else { return nil }
            let weight = entry.ratio > 1 ? entry.ratio / 100 : entry.ratio
            guard weight >= 0.015, weight <= 1 else { return nil }
            return Swatch(color: color, weight: weight)
        }
    }

    static func recommend(base: PairingColor, records: [ColorPaletteRecord]) -> ColorRecommendationResult {
        var candidates: [ColorPairEvidence] = []
        var popular: [PairingColor: Double] = [:]
        var result = ColorRecommendationResult()
        for record in records {
            if Task.isCancelled { return ColorRecommendationResult() }
            let colors = swatches(record)
            guard !colors.isEmpty else { continue }
            result.indexedPhotoCount += 1
            for swatch in colors { popular[swatch.color, default: 0] += swatch.weight }
            guard let anchor = colors.filter({ $0.color.distance(to: base) <= matchDistance })
                .min(by: { $0.color.distance(to: base) < $1.color.distance(to: base) }) else { continue }
            result.matchedPhotoCount += 1
            for swatch in colors where swatch.color.distance(to: base) >= minimumSeparation
                && swatch.color.distance(to: anchor.color) >= minimumSeparation {
                let closeness = 1 - anchor.color.distance(to: base) / (matchDistance * 1.5)
                candidates.append(ColorPairEvidence(id: record.id, base: anchor.color, companion: swatch.color,
                    score: sqrt(anchor.weight * swatch.weight) * closeness))
            }
        }
        for (color, _) in popular.sorted(by: { $0.value == $1.value ? $0.key.hex < $1.key.hex : $0.value > $1.value }) {
            if result.suggestedColors.allSatisfy({ $0.distance(to: color) > 0.23 }) {
                result.suggestedColors.append(color)
                if result.suggestedColors.count == 10 { break }
            }
        }
        // Representatives are real extracted colors. Each photo contributes at most once per group.
        let ordered = candidates.sorted { $0.score == $1.score
            ? $0.companion.hex + $0.id.uuidString < $1.companion.hex + $1.id.uuidString : $0.score > $1.score }
        var groups: [(color: PairingColor, photos: [UUID: ColorPairEvidence])] = []
        for candidate in ordered {
            if Task.isCancelled { return ColorRecommendationResult() }
            if let index = groups.indices.filter({ groups[$0].color.distance(to: candidate.companion) <= clusterDistance })
                .min(by: { groups[$0].color.distance(to: candidate.companion) < groups[$1].color.distance(to: candidate.companion) }) {
                if groups[index].photos[candidate.id] == nil { groups[index].photos[candidate.id] = candidate }
            } else {
                groups.append((candidate.companion, [candidate.id: candidate]))
            }
        }
        result.recommendations = groups.map { group in
            ColorRecommendation(color: group.color, evidence: group.photos.values.sorted {
                $0.score == $1.score ? $0.id.uuidString < $1.id.uuidString : $0.score > $1.score
            })
        }.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        return result
    }
}
