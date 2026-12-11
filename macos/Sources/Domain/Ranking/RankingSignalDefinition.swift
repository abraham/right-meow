package struct RankingSignalDefinition: Identifiable, Equatable, Sendable {
    package let id: RankingSignalID
    package let title: String
    package let detail: String
    package let weight: RankingSignalWeight
    package let group: RankingSignalGroup
    /// Category recorded on the signal's `ScoreComponent`.
    package let category: SignalCategory
    /// Severity of the signal's `RankingReason` badge, when it shows one.
    package let severity: ReasonSeverity
    /// Points added to the base weight under each preset; presets not listed add nothing.
    package let presetBoosts: [RankingPreset: Double]
    /// Settings toggle that scales this signal down while off.
    package let toggle: RankingToggle?

    package var baseWeightLabel: String { weight.label }

    package init(
        id: RankingSignalID,
        title: String,
        detail: String,
        weight: RankingSignalWeight,
        group: RankingSignalGroup,
        category: SignalCategory,
        severity: ReasonSeverity = .normal,
        presetBoosts: [RankingPreset: Double] = [:],
        toggle: RankingToggle? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.weight = weight
        self.group = group
        self.category = category
        self.severity = severity
        self.presetBoosts = presetBoosts
        self.toggle = toggle
    }
}

package enum RankingSignalWeight: Equatable, Sendable {
    case fixed(Double)
    case range(min: Double, max: Double)

    package var label: String {
        switch self {
        case .fixed(let value):
            Self.signedIntLabel(value)
        case .range(let minVal, let maxVal):
            "\(Self.signedIntLabel(minVal))…\(Self.signedIntLabel(maxVal))"
        }
    }

    private static func signedIntLabel(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded >= 0 ? "+\(rounded)" : "\(rounded)"
    }
}

package enum RankingSignalGroup: String, CaseIterable, Equatable, Sendable {
    case copilot = "Copilot"
    case pullRequests = "Pull Requests"
    case reviewsAndMentions = "Reviews & Mentions"
    case issuesAndRepos = "Issues & Repositories"
    case notifications = "Notifications"
    case boosts = "Boosts"
    case dampeners = "Dampeners"
    case time = "Time Dynamics"
}

package enum SignalCategory: String, Codable, Equatable, Sendable {
    case copilot
    case prBlocker
    case review
    case mention
    case prShip
    case assigned
    case repository
    case notification
    case modifier
    case time
}

package enum ReasonSeverity: String, Codable, Equatable, Sendable {
    case critical
    case high
    case normal
    case info
}
