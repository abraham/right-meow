package struct RankingPolicy: Codable, Equatable, Sendable {
    package static let minSignalMultiplier: Double = 0.1
    package static let maxSignalMultiplier: Double = 2.0
    package static let defaultSignalMultiplier: Double = 1.0
    package static let signalMultiplierStep: Double = 0.1

    package var preset: RankingPreset
    package var prioritizePRBlockers: Bool
    package var prioritizeCopilotSessions: Bool
    package var boostMentionsAndReviews: Bool
    package var includeDraftPRs: Bool
    /// Per-signal multipliers in `0.1...2.0`; omitted entries default to `1.0`.
    package var signalMultipliers: [RankingSignalID: Double]

    package static let balanced = Self(
        preset: .balanced,
        prioritizePRBlockers: true,
        prioritizeCopilotSessions: true,
        boostMentionsAndReviews: true,
        includeDraftPRs: true,
        signalMultipliers: [:]
    )

    package init(
        preset: RankingPreset = .balanced,
        prioritizePRBlockers: Bool = true,
        prioritizeCopilotSessions: Bool = true,
        boostMentionsAndReviews: Bool = true,
        includeDraftPRs: Bool = true,
        signalMultipliers: [RankingSignalID: Double] = [:]
    ) {
        self.preset = preset
        self.prioritizePRBlockers = prioritizePRBlockers
        self.prioritizeCopilotSessions = prioritizeCopilotSessions
        self.boostMentionsAndReviews = boostMentionsAndReviews
        self.includeDraftPRs = includeDraftPRs
        var normalized: [RankingSignalID: Double] = [:]
        for (signalID, value) in signalMultipliers {
            let clamped = Self.clampedSignalMultiplier(value)
            if abs(clamped - Self.defaultSignalMultiplier) >= 0.001 {
                normalized[signalID] = clamped
            }
        }
        self.signalMultipliers = normalized
    }

    private enum CodingKeys: String, CodingKey {
        case preset
        case prioritizePRBlockers
        case prioritizeCopilotSessions
        case boostMentionsAndReviews
        case includeDraftPRs
        case signalMultipliers
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let preset = try container.decode(RankingPreset.self, forKey: .preset)
        let prioritizePRBlockers = try container.decode(Bool.self, forKey: .prioritizePRBlockers)
        let prioritizeCopilotSessions = try container.decode(Bool.self, forKey: .prioritizeCopilotSessions)
        let boostMentionsAndReviews = try container.decode(Bool.self, forKey: .boostMentionsAndReviews)
        let includeDraftPRs = try container.decode(Bool.self, forKey: .includeDraftPRs)
        // Decode as [String: Double] so persisted preferences stay wire-compatible and ignore retired/unknown keys.
        let rawMultipliers = try container.decodeIfPresent([String: Double].self, forKey: .signalMultipliers) ?? [:]
        var typedMultipliers: [RankingSignalID: Double] = [:]
        for (rawKey, value) in rawMultipliers {
            if let signalID = RankingSignalID(rawValue: rawKey) {
                typedMultipliers[signalID] = value
            }
        }
        self.init(
            preset: preset,
            prioritizePRBlockers: prioritizePRBlockers,
            prioritizeCopilotSessions: prioritizeCopilotSessions,
            boostMentionsAndReviews: boostMentionsAndReviews,
            includeDraftPRs: includeDraftPRs,
            signalMultipliers: typedMultipliers
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preset, forKey: .preset)
        try container.encode(prioritizePRBlockers, forKey: .prioritizePRBlockers)
        try container.encode(prioritizeCopilotSessions, forKey: .prioritizeCopilotSessions)
        try container.encode(boostMentionsAndReviews, forKey: .boostMentionsAndReviews)
        try container.encode(includeDraftPRs, forKey: .includeDraftPRs)
        let rawMultipliers = Dictionary(uniqueKeysWithValues: signalMultipliers.map { ($0.key.rawValue, $0.value) })
        try container.encode(rawMultipliers, forKey: .signalMultipliers)
    }

    package static func clampedSignalMultiplier(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSignalMultiplier }
        let clamped = min(max(value, minSignalMultiplier), maxSignalMultiplier)
        return (clamped * 10).rounded() / 10
    }

    package func multiplier(for signalID: RankingSignalID) -> Double {
        guard let raw = signalMultipliers[signalID] else {
            return Self.defaultSignalMultiplier
        }
        return Self.clampedSignalMultiplier(raw)
    }

    package mutating func setMultiplier(_ value: Double, for signalID: RankingSignalID) {
        let normalized = Self.clampedSignalMultiplier(value)
        if abs(normalized - Self.defaultSignalMultiplier) < 0.001 {
            signalMultipliers.removeValue(forKey: signalID)
        } else {
            signalMultipliers[signalID] = normalized
        }
    }

    package var hasCustomSignalMultipliers: Bool {
        !signalMultipliers.isEmpty
    }

    /// Effective weight of a matched signal: its base weight plus this policy's preset boost, scaled by its toggle
    /// (while off) and the user's per-signal multiplier.
    func resolvedWeight(for signalID: RankingSignalID) -> Double {
        let definition = signalID.definition
        let boosted = signalID.baseWeight + (definition?.presetBoosts[preset] ?? 0)
        let toggleScale = definition?.toggle.map { $0.isEnabled(in: self) ? 1.0 : $0.disabledScale } ?? 1.0
        return boosted * toggleScale * multiplier(for: signalID)
    }

    /// Canonical catalog of every user-configurable deterministic ranking signal, derived from `RankingSignalID`.
    package static let allSignals: [RankingSignalDefinition] = RankingSignalID.allCases.compactMap(\.definition)
}

package enum RankingPreset: String, Codable, Equatable, CaseIterable, Sendable {
    case balanced
    case unblockTeam
    case shipMyPRs
    case inboxTriage
}

/// Settings toggles that scale a family of signals down while turned off.
package enum RankingToggle: Equatable, Sendable {
    case prBlockers
    case copilotSessions
    case mentionsAndReviews

    package func isEnabled(in policy: RankingPolicy) -> Bool {
        switch self {
        case .prBlockers: policy.prioritizePRBlockers
        case .copilotSessions: policy.prioritizeCopilotSessions
        case .mentionsAndReviews: policy.boostMentionsAndReviews
        }
    }

    /// Weight scale applied to this toggle's signals while it's off.
    package var disabledScale: Double {
        switch self {
        case .prBlockers: 0.50
        case .copilotSessions: 0.45
        case .mentionsAndReviews: 0.70
        }
    }
}
