package import Foundation

package protocol TaskPrioritizing: Sendable {
    func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask]
}

package struct RankingContext: Equatable, Sendable {
    package let currentUserLogin: String
    package let scope: WorkspaceScope
    package let now: Date
    package let snoozedIDs: Set<TaskCanonicalID>
    package let skippedIDs: Set<TaskCanonicalID>
    /// Expiration timestamps for snoozes that recently woke within `RankingTuning.snoozeWakeWindow`.
    package let recentlyExpiredSnoozeDates: [TaskCanonicalID: Date]

    package init(
        currentUserLogin: String,
        scope: WorkspaceScope,
        now: Date,
        snoozedIDs: Set<TaskCanonicalID> = [],
        skippedIDs: Set<TaskCanonicalID> = [],
        recentlyExpiredSnoozeDates: [TaskCanonicalID: Date] = [:]
    ) {
        self.currentUserLogin = currentUserLogin
        self.scope = scope
        self.now = now
        self.snoozedIDs = snoozedIDs
        self.skippedIDs = skippedIDs
        self.recentlyExpiredSnoozeDates = recentlyExpiredSnoozeDates
    }
}
