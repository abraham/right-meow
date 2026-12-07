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
            deterministicScore: 90,
            reasons: [
                RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: "pr.authored.merge_conflict")
            ]
        )

        let builder = DisplaySnapshotBuilder()
        let snapshot = await Task.detached {
            builder.buildFocusQueue(
                scope: .personal(ownerLogin: "abraham"),
                rankedTasks: [ranked],
                snoozedCount: 2
            )
        }.value

        #expect(snapshot.scopeTitle == "Personal (abraham)")
        #expect(snapshot.totalQueuedCount == 1)
        #expect(snapshot.snoozedCount == 2)
        #expect(snapshot.focusedCard?.kindLabel == "PR #418")
        #expect(snapshot.focusedCard?.repositoryFullName == "abraham/right-meow")
        #expect(snapshot.focusedCard?.sourceLabels == ["Authored PR", "Direct Mention"])
    }

    @Test("Motion resolves reduced animation when Reduce Motion is enabled")
    func motionRespectsReduceMotion() {
        #expect(Motion.resolve(Motion.cardSwap, reduceMotion: true) == Motion.reduced)
        #expect(Motion.resolve(Motion.cardSwap, reduceMotion: false) == Motion.cardSwap)
    }
}
