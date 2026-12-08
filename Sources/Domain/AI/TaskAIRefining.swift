import Foundation

package struct AIAnnotation: Equatable, Sendable {
    package let rationale: String
    package let tier: AICapabilityTier
    package let scoreDelta: Double

    package init(rationale: String, tier: AICapabilityTier, scoreDelta: Double) {
        self.rationale = rationale
        self.tier = tier
        self.scoreDelta = scoreDelta
    }
}

package struct AIRefinement: Codable, Equatable, Sendable {
    package let canonicalID: String
    package let scoreDelta: Double
    package let rationale: String

    package init(canonicalID: String, scoreDelta: Double, rationale: String) {
        self.canonicalID = canonicalID
        self.scoreDelta = scoreDelta
        self.rationale = rationale
    }
}

/// Fast-follow adapter protocol executing AI task refinement through `AIPipelineExecuting` (`docs/ai.md`).
package protocol TaskAIRefining: Sendable {
    func refine(
        topCandidates: [RankedTask],
        tier: AICapabilityTier,
        context: RankingContext
    ) async -> AIExecutionOutcome<[AIRefinement]>
}

/// Pure closed-world validator & applier for AI refinements in `Domain`.
package enum TaskAIRefinementGuardrails {
    package static func maxCandidates(for tier: AICapabilityTier) -> Int {
        switch tier {
        case .onDeviceSimple: 8
        case .remoteComplex: 20
        }
    }

    package static func maxDelta(for tier: AICapabilityTier) -> Double {
        switch tier {
        case .onDeviceSimple: 15.0
        case .remoteComplex: 25.0
        }
    }

    /// Validates closed-world ID allowlist, rejects non-finite scores, clamps deltas to tier bounds,
    /// and truncates rationale length.
    package static func validate(
        refinements: [AIRefinement],
        allowedIDs: Set<TaskCanonicalID>,
        tier: AICapabilityTier
    ) -> Result<[AIRefinement], AIValidationFailure> {
        let cap = maxDelta(for: tier)
        var seen = Set<String>()
        var sanitized: [AIRefinement] = []

        for refinement in refinements {
            let cid = TaskCanonicalID(refinement.canonicalID)
            guard allowedIDs.contains(cid) else {
                return .failure(AIValidationFailure(reason: "Unknown or ineligible task ID: \(refinement.canonicalID)"))
            }
            guard refinement.scoreDelta.isFinite else {
                return .failure(AIValidationFailure(reason: "Non-finite scoreDelta for \(refinement.canonicalID)"))
            }
            guard !seen.contains(refinement.canonicalID) else {
                return .failure(AIValidationFailure(reason: "Duplicate refinement for \(refinement.canonicalID)"))
            }
            seen.insert(refinement.canonicalID)

            let clampedDelta = min(max(refinement.scoreDelta, -cap), cap)
            let trimmedRationale = String(
                refinement.rationale.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
            sanitized.append(
                AIRefinement(
                    canonicalID: refinement.canonicalID,
                    scoreDelta: clampedDelta,
                    rationale: trimmedRationale.isEmpty ? "AI adjustment" : trimmedRationale
                )
            )
        }
        return .success(sanitized)
    }

    /// Applies already-validated refinements onto deterministic `RankedTask`s and re-sorts cleanly.
    package static func apply(
        refinements: [AIRefinement],
        tier: AICapabilityTier,
        to tasks: [RankedTask]
    ) -> [RankedTask] {
        assertNotMainThread()
        guard !refinements.isEmpty else { return tasks }
        let byID = Dictionary(uniqueKeysWithValues: refinements.map { ($0.canonicalID, $0) })

        let updated = tasks.map { task -> RankedTask in
            guard let ref = byID[task.id.rawValue] else { return task }
            let cap = maxDelta(for: tier)
            let clamped = min(max(ref.scoreDelta, -cap), cap)
            var components = task.components
            components.append(
                ScoreComponent(
                    signalID: "ai.refinement.\(tier.rawValue)",
                    delta: clamped,
                    explanation: ref.rationale,
                    category: .modifier
                )
            )
            return RankedTask(
                item: task.item,
                primarySignalID: task.primarySignalID,
                deterministicScore: task.deterministicScore,
                finalScore: task.deterministicScore + clamped,
                components: components,
                reasons: task.reasons,
                aiAnnotation: AIAnnotation(rationale: ref.rationale, tier: tier, scoreDelta: clamped)
            )
        }

        return updated.sorted { lhs, rhs in
            if abs(lhs.finalScore - rhs.finalScore) > 0.001 {
                return lhs.finalScore > rhs.finalScore
            }
            if abs(lhs.deterministicScore - rhs.deterministicScore) > 0.001 {
                return lhs.deterministicScore > rhs.deterministicScore
            }
            return lhs.id < rhs.id
        }
    }
}
