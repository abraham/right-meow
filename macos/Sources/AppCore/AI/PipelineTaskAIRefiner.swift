package import Domain
import Foundation

/// Concrete `TaskAIRefining` adapter that packages top-K ranked candidates into an
/// `AIInferenceRequest<[AIRefinement]>` with closed-world ID allowlist & delta clamping
/// and executes it through `AIPipelineExecuting` (`docs/ai.md`).
package struct PipelineTaskAIRefiner: TaskAIRefining {
    private let pipeline: any AIPipelineExecuting
    private let tuning: RankingTuning

    package init(pipeline: any AIPipelineExecuting, tuning: RankingTuning = .default) {
        self.pipeline = pipeline
        self.tuning = tuning
    }

    package func refine(
        topCandidates: [RankedTask],
        tier: AICapabilityTier,
        context: RankingContext
    ) async -> AIExecutionOutcome<[AIRefinement]> {
        assertNotMainThread()
        guard !topCandidates.isEmpty else {
            return .unavailable(.unavailable(reason: "No candidates to refine"))
        }

        let maxK = tuning.aiLimits(for: tier).maxCandidates
        let bounded = Array(topCandidates.prefix(maxK))
        let allowedIDs = Set(bounded.map(\.id))

        var payload: [String: String] = [:]
        for (index, candidate) in bounded.enumerated() {
            let reasonSummary = candidate.reasons.map(\.badgeText).joined(separator: ", ")
            payload["task_\(index)"] =
                "\(candidate.id.rawValue)|score=\(Int(candidate.deterministicScore))|title=\(candidate.item.title)|reasons=\(reasonSummary)"
        }

        let timeout: Duration = (tier == .onDeviceSimple) ? .milliseconds(400) : .seconds(4)
        let request = AIInferenceRequest<[AIRefinement]>(
            promptID: "prioritization.refine",
            promptVersion: 1,
            requestedTier: tier,
            allowTierDowngrade: false,
            workspaceScope: context.scope,
            containsPrivateRepoData: true,
            systemInstructions: "Return bounded JSON score refinements strictly for the provided task IDs.",
            untrustedPayload: payload,
            timeout: timeout,
            cacheTTL: 300,
            validateOutput: { refinements in
                TaskAIRefinementGuardrails.validate(
                    refinements: refinements,
                    allowedIDs: allowedIDs,
                    tier: tier,
                    tuning: tuning
                )
            }
        )

        return await pipeline.execute(request)
    }
}
