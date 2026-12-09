import Domain
import Foundation
import Testing
import UI

@Suite("DisplaySnapshotBuilder & Motion")
struct SnapshotBuilderAndMotionTests {
    @Test("DisplaySnapshotBuilder builds FocusQueueSnapshot off-main")
    func snapshotBuilderRunsOffMain() async {
        let item = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Fix org switch race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "abraham",
            sources: [.authoredPR, .directMention],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let ranked = RankedTask(
            item: item,
            primarySignalID: .prAuthoredMergeConflict,
            deterministicScore: 80,
            components: [
                ScoreComponent(
                    signalID: .prAuthoredMergeConflict, delta: 90, explanation: "Merge conflict", category: .prBlocker),
                ScoreComponent(
                    signalID: .modParked, delta: -10, explanation: "Parked: Backlog", category: .modifier),
            ],
            reasons: [
                RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: .prAuthoredMergeConflict)
            ]
        )

        let builder = DisplaySnapshotBuilder()
        let snapshot = await Task.detached {
            builder.buildFocusQueue(
                scope: .personal(ownerLogin: "abraham"),
                rankedTasks: [ranked],
                snoozedCount: 2,
                skippedCount: 1
            )
        }.value

        #expect(snapshot.scopeTitle == "Personal (abraham)")
        #expect(snapshot.totalQueuedCount == 1)
        #expect(snapshot.snoozedCount == 2)
        #expect(snapshot.skippedCount == 1)
        #expect(snapshot.focusedCard?.kindLabel == "PR #418")
        #expect(snapshot.focusedCard?.repositoryFullName == "abraham/right-meow")
        #expect(snapshot.focusedCard?.sourceLabels == ["Authored PR", "Direct Mention"])
        #expect(snapshot.focusedCard?.scoreBreakdown?.finalScoreText == "80")
        #expect(snapshot.focusedCard?.scoreBreakdown?.components.map(\.deltaText) == ["+90", "-10"])
        #expect(snapshot.focusedCard?.scoreBreakdown?.components.map(\.isPositive) == [true, false])
    }

    @Test("Motion resolves reduced animation when Reduce Motion is enabled")
    func motionRespectsReduceMotion() {
        #expect(Motion.resolve(Motion.cardSwap, reduceMotion: true) == Motion.reduced)
        #expect(Motion.resolve(Motion.cardSwap, reduceMotion: false) == Motion.cardSwap)
    }
}
