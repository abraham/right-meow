import Domain
import Foundation
import GRDB

extension GitHubCacheDatabase {
    static func decodeEntity(_ row: Row) -> TaskItem? {
        guard let canonicalID: String = row["canonical_id"],
            let repoOwner: String = row["repo_owner"],
            let repoName: String = row["repo_name"],
            let kindRaw: String = row["kind"],
            let kind = TaskKind(rawValue: kindRaw),
            let title: String = row["title"],
            let urlString: String = row["url"],
            let url = URL(string: urlString),
            let authorLogin: String = row["author_login"],
            let updatedAt: Double = row["updated_at"]
        else {
            return nil
        }
        let decoder = JSONDecoder()
        let sources: Set<TaskSource> =
            (row["sources_json"] as String?)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? decoder.decode([TaskSource].self, from: $0) }
            .map(Set.init) ?? []
        let lastHuman: Double? = row["last_human_activity_at"]
        let copilotRaw: String? = row["copilot_state"]
        let prHealth: PRHealth? = (row["pr_health_json"] as String?)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? decoder.decode(CodablePRHealth.self, from: $0) }?
            .toDomain()
        let issueMetadata: IssueMetadata? = (row["issue_metadata_json"] as String?)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? decoder.decode(CodableIssueMetadata.self, from: $0) }?
            .toDomain()

        let workflow: WorkflowMetadata? = (row["workflow_json"] as String?)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? decoder.decode(CodableWorkflowMetadata.self, from: $0) }?
            .toDomain()
        let authorAvatarURL: URL? = (row["author_avatar_url"] as String?).flatMap(URL.init(string:))

        return TaskItem(
            canonicalID: TaskCanonicalID(canonicalID),
            repoOwner: repoOwner,
            repoName: repoName,
            kind: kind,
            number: row["number"],
            title: title,
            url: url,
            authorLogin: authorLogin,
            authorAvatarURL: authorAvatarURL,
            isAuthorBot: (row["is_author_bot"] as Int? ?? 0) != 0,
            sources: sources,
            isOpen: (row["is_open"] as Int? ?? 1) != 0,
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            lastHumanActivityAt: lastHuman.map(Date.init(timeIntervalSince1970:)),
            lastActivityByCurrentUser: (row["last_activity_by_current_user"] as Int? ?? 0) != 0,
            prHealth: prHealth,
            issueMetadata: issueMetadata,
            workflow: workflow,
            copilotState: copilotRaw.flatMap(CopilotSessionState.init(rawValue:)),
            linkedPRNumber: row["linked_pr_number"],
            linkedIssueNumber: row["linked_issue_number"],
            notificationThreadID: row["notification_thread_id"]
        )
    }
}

/// JSON form of WorkflowMetadata stored in cached_entities.workflow_json.
struct CodableWorkflowMetadata: Codable {
    let labels: [String]
    let projectStatuses: [String]

    init(_ domain: WorkflowMetadata) {
        self.labels = domain.labels
        self.projectStatuses = domain.projectStatuses
    }

    func toDomain() -> WorkflowMetadata {
        WorkflowMetadata(labels: labels, projectStatuses: projectStatuses)
    }
}

/// JSON form of IssueMetadata stored in cached_entities.issue_metadata_json.
struct CodableIssueMetadata: Codable {
    let labels: [String]
    let issueType: String?
    let ancestorIssueIDs: [String]
    /// Optional so rows cached before blocker tracking still decode.
    let openBlockerCount: Int?

    init(_ domain: IssueMetadata) {
        self.labels = domain.labels
        self.issueType = domain.issueType
        self.ancestorIssueIDs = domain.ancestorIssueIDs.map(\.rawValue)
        self.openBlockerCount = domain.openBlockerCount
    }

    func toDomain() -> IssueMetadata {
        IssueMetadata(
            labels: labels,
            issueType: issueType,
            ancestorIssueIDs: ancestorIssueIDs.map(TaskCanonicalID.init),
            openBlockerCount: openBlockerCount ?? 0
        )
    }
}

/// JSON form of PRHealth stored in cached_entities.pr_health_json.
struct CodablePRHealth: Codable {
    enum CodableChecks: Codable {
        case passing
        case failing(Int)
        case pending
        case unknown(String)
    }

    let isDraft: Bool
    let mergeable: String?
    let mergeableUnknown: String?
    let checks: CodableChecks
    let reviewDecision: String?
    let reviewUnknown: String?
    let unresolvedThreads: Bool?
    let unresolvedUnknown: String?
    let additions: Int?
    let deletions: Int?
    /// Optional so rows cached before workflow-approval tracking still decode.
    let workflowsAwaitingApprovalCount: Int?

    init(_ domain: PRHealth) {
        self.isDraft = domain.isDraft
        switch domain.mergeableState {
        case .known(let value):
            self.mergeable = value.rawValue
            self.mergeableUnknown = nil
        case .unknown(let reason):
            self.mergeable = nil
            self.mergeableUnknown = reason
        }
        switch domain.checksState {
        case .known(.passing): self.checks = .passing
        case .known(.failing(let count)): self.checks = .failing(count)
        case .known(.pending): self.checks = .pending
        case .unknown(let reason): self.checks = .unknown(reason)
        }
        switch domain.reviewDecision {
        case .known(let value):
            self.reviewDecision = value.rawValue
            self.reviewUnknown = nil
        case .unknown(let reason):
            self.reviewDecision = nil
            self.reviewUnknown = reason
        }
        switch domain.hasUnresolvedReviewThreads {
        case .known(let value):
            self.unresolvedThreads = value
            self.unresolvedUnknown = nil
        case .unknown(let reason):
            self.unresolvedThreads = nil
            self.unresolvedUnknown = reason
        }
        self.additions = domain.additions
        self.deletions = domain.deletions
        self.workflowsAwaitingApprovalCount = domain.workflowsAwaitingApprovalCount
    }

    func toDomain() -> PRHealth {
        let mergeableState: SignalAvailability<MergeableState> =
            mergeable.flatMap(MergeableState.init(rawValue:)).map { .known($0) }
            ?? .unknown(reason: mergeableUnknown ?? "unknown")
        let checksState: SignalAvailability<ChecksRollup> =
            switch checks {
            case .passing: .known(.passing)
            case .failing(let c): .known(.failing(count: c))
            case .pending: .known(.pending)
            case .unknown(let r): .unknown(reason: r)
            }
        let reviewState: SignalAvailability<ReviewDecision> =
            reviewDecision.flatMap(ReviewDecision.init(rawValue:)).map { .known($0) }
            ?? .unknown(reason: reviewUnknown ?? "unknown")
        let threadsState: SignalAvailability<Bool> =
            unresolvedThreads.map { .known($0) }
            ?? .unknown(reason: unresolvedUnknown ?? "unknown")
        return PRHealth(
            isDraft: isDraft,
            mergeableState: mergeableState,
            checksState: checksState,
            reviewDecision: reviewState,
            hasUnresolvedReviewThreads: threadsState,
            additions: additions,
            deletions: deletions,
            workflowsAwaitingApprovalCount: workflowsAwaitingApprovalCount ?? 0
        )
    }
}
