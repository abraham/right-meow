package struct RankedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { item.canonicalID }
    package let item: TaskItem
    package let primarySignalID: RankingSignalID?
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason]
    package let aiAnnotation: AIAnnotation?

    package var primarySignalScore: Double {
        guard let primarySignalID else { return 0 }
        return components.first { $0.signalID == primarySignalID }?.delta ?? 0
    }

    /// Most urgent tier across every matched signal and modifier, not just the reasons that fit on the card.
    package var urgency: FocusUrgencyTier {
        FocusUrgencyTier(signalIDs: [primarySignalID].compactMap { $0 } + components.map(\.signalID))
    }

    package init(
        item: TaskItem,
        primarySignalID: RankingSignalID? = nil,
        deterministicScore: Double,
        finalScore: Double? = nil,
        components: [ScoreComponent] = [],
        reasons: [RankingReason] = [],
        aiAnnotation: AIAnnotation? = nil
    ) {
        self.item = item
        self.primarySignalID = primarySignalID
        self.deterministicScore = deterministicScore
        self.finalScore = finalScore ?? deterministicScore
        self.components = components
        self.reasons = reasons
        self.aiAnnotation = aiAnnotation
    }
}

package struct ScoreComponent: Equatable, Sendable {
    package let signalID: RankingSignalID
    package let delta: Double
    package let explanation: String
    package let category: SignalCategory
    /// Reason badge this component can surface on the Focus Card; `nil` for score-only adjustments.
    package let badgeText: String?

    package init(
        signalID: RankingSignalID,
        delta: Double,
        explanation: String,
        category: SignalCategory,
        badgeText: String? = nil
    ) {
        self.signalID = signalID
        self.delta = delta
        self.explanation = explanation
        self.category = category
        self.badgeText = badgeText
    }
}

package struct RankingReason: Equatable, Sendable {
    package let badgeText: String
    package let severity: ReasonSeverity
    package let signalID: RankingSignalID

    package init(badgeText: String, severity: ReasonSeverity, signalID: RankingSignalID) {
        self.badgeText = badgeText
        self.severity = severity
        self.signalID = signalID
    }
}
