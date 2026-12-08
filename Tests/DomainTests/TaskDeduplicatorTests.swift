import Domain
import Foundation
import Testing

@Suite("TaskDeduplicator Tests")
struct TaskDeduplicatorTests {
    private let deduplicator = TaskDeduplicator()
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    @Test(
        "Merges PR across Authored PR, Issue-typed Notification, Direct Mention, and Linked Copilot Session regardless of input order"
    )
    func fourSourceMergeIsCommutative() async {
        let prItem = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Fix pagination race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "abraham",
            isAuthorBot: false,
            sources: [.authoredPR],
            isOpen: true,
            updatedAt: baseTime.addingTimeInterval(100),
            lastHumanActivityAt: baseTime.addingTimeInterval(100),
            lastActivityByCurrentUser: false,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .known(.failing(count: 2)),
                reviewDecision: .known(.changesRequested),
                hasUnresolvedReviewThreads: .known(true),
                additions: 142,
                deletions: 38
            ),
            workflow: WorkflowMetadata(labels: ["status: backlog"], projectStatuses: ["Backlog"])
        )

        // Notification referencing /issues/418 (shared GitHub numbering!) with synthetic author "github"
        let notifItem = TaskItem(
            canonicalID: TaskCanonicalID("issue:Abraham/Right-Meow#418"),
            repoOwner: "Abraham",
            repoName: "Right-Meow",
            kind: .issue,
            number: 418,
            title: "Fix pagination race",
            url: URL(string: "https://github.com/Abraham/Right-Meow/issues/418")!,
            authorLogin: "github",
            isAuthorBot: false,
            sources: [.unreadNotification(reason: .mention)],
            isOpen: true,
            updatedAt: baseTime.addingTimeInterval(150),
            lastHumanActivityAt: baseTime.addingTimeInterval(150),
            notificationThreadID: "thread_418"
        )

        let mentionItem = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Fix pagination race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "abraham",
            isAuthorBot: false,
            sources: [.directMention],
            isOpen: true,
            updatedAt: baseTime.addingTimeInterval(120)
        )

        // Copilot task linked to PR #418 arriving with a copilot: canonical ID
        let copilotItem = TaskItem(
            canonicalID: TaskCanonicalID("copilot:task-418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .copilotSession,
            number: nil,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/task-418")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "task-418")],
            isOpen: true,
            updatedAt: baseTime.addingTimeInterval(200),
            copilotState: .waitingForUser,
            linkedPRNumber: 418
        )

        let forward = await Task.detached {
            self.deduplicator.deduplicate([prItem, notifItem, mentionItem, copilotItem])
        }.value
        let reversed = await Task.detached {
            self.deduplicator.deduplicate([copilotItem, mentionItem, notifItem, prItem])
        }.value
        // Merging copilot + notification before GraphQL PR must also yield the exact same result (associativity).
        let copilotNotifFirst = await Task.detached {
            self.deduplicator.deduplicate([copilotItem, notifItem, prItem, mentionItem])
        }.value

        #expect(forward.count == 1)
        #expect(reversed == forward)
        #expect(copilotNotifFirst == forward)

        let unified = forward[0]
        #expect(unified.canonicalID == TaskCanonicalID("pr:abraham/right-meow#418"))
        #expect(unified.kind == .pullRequest)
        #expect(unified.number == 418)
        #expect(unified.title == "Fix pagination race")
        #expect(unified.url == URL(string: "https://github.com/abraham/right-meow/pull/418"))
        #expect(unified.authorLogin == "abraham")
        #expect(unified.isAuthorBot == false)
        #expect(unified.notificationThreadID == "thread_418")
        #expect(unified.copilotState == .waitingForUser)
        #expect(unified.linkedPRNumber == 418)
        #expect(unified.updatedAt == baseTime.addingTimeInterval(200))
        #expect(unified.prHealth?.mergeableState == .known(.conflicting))
        // Newer copies without workflow data (notification, mention, Copilot) must not drop the PR's labels/statuses.
        #expect(unified.workflow == prItem.workflow)
        #expect(reversed[0].workflow == prItem.workflow)
        #expect(
            unified.sources == [
                .authoredPR,
                .unreadNotification(reason: .mention),
                .directMention,
                .copilotAgentTask(taskID: "task-418"),
            ])

        // Commutativity check across reversed order
        #expect(reversed[0].canonicalID == unified.canonicalID)
        #expect(reversed[0].kind == unified.kind)
        #expect(reversed[0].sources == unified.sources)
        #expect(reversed[0].authorLogin == unified.authorLogin)
        #expect(reversed[0].url == unified.url)
        #expect(reversed[0].copilotState == unified.copilotState)
        #expect(reversed[0].prHealth == unified.prHealth)
        #expect(reversed[0].notificationThreadID == unified.notificationThreadID)
    }

    @Test("Merges PRHealth field-by-field preferring .known values over .unknown")
    func prHealthPrefersKnownOverUnknown() async {
        let partialA = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme/api#10"),
            repoOwner: "acme",
            repoName: "api",
            kind: .pullRequest,
            number: 10,
            title: "PR 10",
            url: URL(string: "https://github.com/acme/api/pull/10")!,
            authorLogin: "sara",
            sources: [.authoredPR],
            updatedAt: baseTime,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .unknown(reason: "rate_limited"),
                reviewDecision: .known(.changesRequested),
                hasUnresolvedReviewThreads: .unknown(reason: "unfetched"),
                additions: 50,
                deletions: nil
            )
        )
        let partialB = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme/api#10"),
            repoOwner: "acme",
            repoName: "api",
            kind: .pullRequest,
            number: 10,
            title: "PR 10",
            url: URL(string: "https://github.com/acme/api/pull/10")!,
            authorLogin: "sara",
            sources: [.assignedPR],
            updatedAt: baseTime.addingTimeInterval(30),
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .unknown(reason: "computing"),
                checksState: .known(.failing(count: 3)),
                reviewDecision: .unknown(reason: "none"),
                hasUnresolvedReviewThreads: .known(true),
                additions: nil,
                deletions: 12
            )
        )

        let result = await Task.detached {
            self.deduplicator.deduplicate([partialA, partialB])
        }.value

        #expect(result.count == 1)
        let health = result[0].prHealth
        #expect(health?.mergeableState == .known(.conflicting))
        #expect(health?.checksState == .known(.failing(count: 3)))
        #expect(health?.reviewDecision == .known(.changesRequested))
        #expect(health?.hasUnresolvedReviewThreads == .known(true))
        #expect(health?.additions == 50)
        #expect(health?.deletions == 12)
    }

    @Test("Prefers actionable Copilot session state (waiting_for_user > failed > completed > in_progress)")
    func copilotSessionStatePrecedence() async {
        func makeSession(id: String, state: CopilotSessionState, offset: TimeInterval) -> TaskItem {
            TaskItem(
                canonicalID: TaskCanonicalID("pr:acme/api#892"),
                repoOwner: "acme",
                repoName: "api",
                kind: .pullRequest,
                number: 892,
                title: "Add backoff",
                url: URL(string: "https://github.com/acme/api/pull/892")!,
                authorLogin: "copilot-swe-agent[bot]",
                isAuthorBot: true,
                sources: [.copilotAgentTask(taskID: id)],
                updatedAt: baseTime.addingTimeInterval(offset),
                copilotState: state,
                linkedPRNumber: 892
            )
        }

        let inProgress = makeSession(id: "t1", state: .inProgress, offset: 300)
        let completed = makeSession(id: "t2", state: .completed, offset: 200)
        let waiting = makeSession(id: "t3", state: .waitingForUser, offset: 100)

        let merged = await Task.detached {
            self.deduplicator.deduplicate([inProgress, completed, waiting])
        }.value
        #expect(merged.count == 1)
        #expect(merged[0].copilotState == .waitingForUser)
        #expect(merged[0].sources.count == 3)
    }

    @Test("Keeps standalone Copilot sessions and standalone notifications distinct from unrelated items")
    func standaloneCopilotAndNotificationsRemainDistinct() async {
        let standaloneCopilot = TaskItem(
            canonicalID: TaskCanonicalID("copilot:solo-1"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .copilotSession,
            number: nil,
            title: "Plan caching layer",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/solo-1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "solo-1")],
            updatedAt: baseTime,
            copilotState: .failed
        )
        let discussionA = TaskItem(
            canonicalID: TaskCanonicalID("notif:thread-a"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .notificationOnly,
            number: nil,
            title: "Discussion A",
            url: URL(string: "https://github.com/abraham/right-meow")!,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .subscribed)],
            updatedAt: baseTime,
            notificationThreadID: "thread-a"
        )
        let discussionADup = TaskItem(
            canonicalID: TaskCanonicalID("notif:thread-a"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .notificationOnly,
            number: nil,
            title: "Discussion A",
            url: URL(string: "https://github.com/abraham/right-meow")!,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .mention)],
            updatedAt: baseTime.addingTimeInterval(10),
            notificationThreadID: "thread-a"
        )

        let result = await Task.detached {
            self.deduplicator.deduplicate([standaloneCopilot, discussionA, discussionADup])
        }.value
        #expect(result.count == 2)
        #expect(result.map(\.canonicalID.rawValue) == ["copilot:solo-1", "notif:thread-a"])
        let notif = result.first { $0.canonicalID == TaskCanonicalID("notif:thread-a") }
        #expect(notif?.sources == [.unreadNotification(reason: .subscribed), .unreadNotification(reason: .mention)])
    }

    @Test("Merging a GraphQL issue with a notification preserves IssueMetadata regardless of input order")
    func issueMetadataPreservedAcrossNotificationMerge() async {
        let metadata = IssueMetadata(
            labels: ["epic"],
            issueType: "Epic",
            ancestorIssueIDs: [TaskCanonicalID("issue:abraham/right-meow#1")]
        )
        let gqlIssue = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#55"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 55,
            title: "Ship ranking v2",
            url: URL(string: "https://github.com/abraham/right-meow/issues/55")!,
            authorLogin: "abraham",
            sources: [.assignedIssue],
            updatedAt: baseTime,
            issueMetadata: metadata
        )
        let notifIssue = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#55"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 55,
            title: "Ship ranking v2",
            url: URL(string: "https://github.com/abraham/right-meow/issues/55")!,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .comment)],
            updatedAt: baseTime.addingTimeInterval(60),
            notificationThreadID: "thread-55"
        )

        let forward = await Task.detached { self.deduplicator.deduplicate([gqlIssue, notifIssue]) }.value
        let reversed = await Task.detached { self.deduplicator.deduplicate([notifIssue, gqlIssue]) }.value

        #expect(forward.count == 1)
        #expect(forward[0].issueMetadata == metadata)
        #expect(reversed[0].issueMetadata == metadata)
    }
}
