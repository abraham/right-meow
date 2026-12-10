import Foundation

// MARK: - GraphQL Workspace Work DTOs

struct GraphQLRequestPayload: Encodable {
    let query: String
    let variables: [String: String]
}

struct GraphQLResponseErrorDTO: Decodable {
    let type: String?
    let message: String
}

struct GraphQLRateLimitDTO: Decodable {
    let cost: Int?
    let remaining: Int
    let resetAt: String?
}

struct PageInfoDTO: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
}

struct SearchConnectionDTO: Decodable {
    let pageInfo: PageInfoDTO
    let nodes: [WorkNodeDTO?]
}

struct SinglePullRequestGraphQLResponseDTO: Decodable {
    struct DataDTO: Decodable {
        struct RepositoryDTO: Decodable {
            let pullRequest: WorkNodeDTO?
        }

        let repository: RepositoryDTO?
        let rateLimit: GraphQLRateLimitDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

struct WorkspaceWorkGraphQLResponseDTO: Decodable {
    struct DataDTO: Decodable {
        let authoredPRs: SearchConnectionDTO?
        let assignedPRs: SearchConnectionDTO?
        let reviewRequestedPRs: SearchConnectionDTO?
        let assignedIssues: SearchConnectionDTO?
        let mentionedItems: SearchConnectionDTO?
        let namespaceItems: SearchConnectionDTO?
        let rateLimit: GraphQLRateLimitDTO?

        func connection(for slice: WorkSearchSlice) -> SearchConnectionDTO? {
            switch slice {
            case .authoredPR: authoredPRs
            case .assignedPR: assignedPRs
            case .reviewRequested: reviewRequestedPRs
            case .assignedIssue: assignedIssues
            case .mention: mentionedItems
            case .ownedRepo: namespaceItems
            }
        }
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

struct PullRequestMergeStatesGraphQLResponseDTO: Decodable {
    struct NodeDTO: Decodable {
        let id: String?
        let mergeStateStatus: String?
    }

    struct DataDTO: Decodable {
        let nodes: [NodeDTO?]?
        let rateLimit: GraphQLRateLimitDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

struct ActorDTO: Decodable {
    let login: String?
    let typeName: String?
    let avatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case login
        case typeName = "__typename"
        case avatarUrl
    }
}

struct RepositoryRefDTO: Decodable {
    struct OwnerDTO: Decodable {
        let login: String
    }
    let name: String
    let isArchived: Bool?
    let owner: OwnerDTO
    let viewerPermission: String?
}

struct CommentConnectionDTO: Decodable {
    struct CommentNodeDTO: Decodable {
        let author: ActorDTO?
        let updatedAt: String
    }
    let nodes: [CommentNodeDTO?]
}

struct ReviewActivityConnectionDTO: Decodable {
    struct ReviewNodeDTO: Decodable {
        let author: ActorDTO?
        let submittedAt: String?
        let updatedAt: String?
    }
    let nodes: [ReviewNodeDTO?]
}

struct ReviewRequestConnectionDTO: Decodable {
    struct ReviewRequestNodeDTO: Decodable {
        struct RequestedReviewerDTO: Decodable {
            let typeName: String?
            let login: String?
            let slug: String?

            enum CodingKeys: String, CodingKey {
                case typeName = "__typename"
                case login
                case slug
            }
        }
        let requestedReviewer: RequestedReviewerDTO?
    }
    let nodes: [ReviewRequestNodeDTO?]
}

struct ReviewThreadConnectionDTO: Decodable {
    struct ThreadNodeDTO: Decodable {
        let isResolved: Bool
    }
    let nodes: [ThreadNodeDTO?]
}

struct CheckSuiteConnectionDTO: Decodable {
    struct CheckSuiteNodeDTO: Decodable {
        struct WorkflowRunDTO: Decodable {
            let databaseId: Int?
        }
        let conclusion: String?
        let workflowRun: WorkflowRunDTO?
    }
    let nodes: [CheckSuiteNodeDTO?]
}

struct CommitChecksConnectionDTO: Decodable {
    struct CommitWrapperDTO: Decodable {
        struct CommitDTO: Decodable {
            struct StatusCheckRollupDTO: Decodable {
                struct ContextsDTO: Decodable {
                    struct ContextNodeDTO: Decodable {
                        let typeName: String?
                        let conclusion: String?
                        let status: String?
                        let state: String?

                        enum CodingKeys: String, CodingKey {
                            case typeName = "__typename"
                            case conclusion
                            case status
                            case state
                        }
                    }
                    let nodes: [ContextNodeDTO?]
                }
                let state: String?
                let contexts: ContextsDTO?
            }
            struct CommitAuthorDTO: Decodable {
                let user: ActorDTO?
            }
            let committedDate: String?
            let author: CommitAuthorDTO?
            let statusCheckRollup: StatusCheckRollupDTO?
            let checkSuites: CheckSuiteConnectionDTO?
        }
        let commit: CommitDTO?
    }
    let nodes: [CommitWrapperDTO?]
}

struct LabelConnectionDTO: Decodable {
    struct LabelNodeDTO: Decodable {
        let name: String
    }
    let nodes: [LabelNodeDTO?]
}

struct ProjectItemConnectionDTO: Decodable {
    struct ItemDTO: Decodable {
        struct StatusDTO: Decodable {
            let name: String?
        }
        let status: StatusDTO?
    }
    let nodes: [ItemDTO?]
}

struct IssueDependenciesSummaryDTO: Decodable {
    /// Count of open issues blocking this one.
    let blockedBy: Int?
}

struct IssueTypeDTO: Decodable {
    let name: String
}

final class ParentIssueDTO: Decodable {
    let number: Int
    let repository: RepositoryRefDTO
    let parent: ParentIssueDTO?
}

struct WorkNodeDTO: Decodable {
    let typeName: String?
    let id: String?
    let number: Int?
    let title: String?
    let url: String?
    let state: String?
    let isDraft: Bool?
    let updatedAt: String?
    let additions: Int?
    let deletions: Int?
    let repository: RepositoryRefDTO?
    let author: ActorDTO?
    let mergeable: String?
    /// Omitted from work searches (too slow); filled in afterwards for merge-ready candidates.
    var mergeStateStatus: String?
    let reviewDecision: String?
    let reviewRequests: ReviewRequestConnectionDTO?
    let commits: CommitChecksConnectionDTO?
    let reviews: ReviewActivityConnectionDTO?
    let reviewThreads: ReviewThreadConnectionDTO?
    let comments: CommentConnectionDTO?
    let labels: LabelConnectionDTO?
    let projectItems: ProjectItemConnectionDTO?
    let issueType: IssueTypeDTO?
    let issueDependenciesSummary: IssueDependenciesSummaryDTO?
    let parent: ParentIssueDTO?

    enum CodingKeys: String, CodingKey {
        case typeName = "__typename"
        case id, number, title, url, state, isDraft, updatedAt, additions, deletions
        case repository, author, mergeable, mergeStateStatus, reviewDecision
        case reviewRequests, commits, reviews, reviewThreads, comments
        case labels, projectItems, issueType, issueDependenciesSummary, parent
    }
}

// MARK: - REST Notification DTOs

struct NotificationDTO: Decodable {
    struct SubjectDTO: Decodable {
        let title: String
        let url: String?
        let type: String
    }

    struct RepoDTO: Decodable {
        struct OwnerDTO: Decodable {
            let login: String
        }
        let name: String
        let fullName: String?
        let htmlURL: String?
        let archived: Bool?
        let owner: OwnerDTO

        enum CodingKeys: String, CodingKey {
            case name
            case fullName = "full_name"
            case htmlURL = "html_url"
            case archived
            case owner
        }
    }

    let id: String
    let reason: String
    let unread: Bool
    let updatedAt: String
    let subject: SubjectDTO
    let repository: RepoDTO

    enum CodingKeys: String, CodingKey {
        case id, reason, unread
        case updatedAt = "updated_at"
        case subject, repository
    }
}

// MARK: - REST Copilot Cloud Agent Task DTOs

struct CopilotTasksEnvelopeDTO: Decodable {
    let tasks: [CopilotTaskDTO]
}

struct CopilotTaskDTO: Decodable {
    struct RepoInfoDTO: Decodable {
        let id: Int?
        let name: String?
        let fullName: String?
        let archived: Bool?
        let owner: OwnerDTO?

        struct OwnerDTO: Decodable {
            let id: Int?
            let login: String?
        }

        enum CodingKeys: String, CodingKey {
            case id, name, archived, owner
            case fullName = "full_name"
        }
    }

    struct ArtifactDTO: Decodable {
        struct ArtifactDataDTO: Decodable {
            let id: Int?
            let globalID: String?
            let number: Int?
            let htmlURL: String?

            enum CodingKeys: String, CodingKey {
                case id, number
                case globalID = "global_id"
                case htmlURL = "html_url"
            }
        }
        let provider: String?
        let type: String?
        let data: ArtifactDataDTO?
    }

    let id: String
    let name: String?
    let prompt: String?
    let state: String?
    let url: String?
    let htmlURL: String?
    let repository: RepoInfoDTO?
    let artifacts: [ArtifactDTO]?
    let archivedAt: String?
    let createdAt: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, prompt, state, url, repository, artifacts
        case htmlURL = "html_url"
        case archivedAt = "archived_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct PullRequestMergeOptionsResponseDTO: Decodable {
    struct DataDTO: Decodable {
        struct RepositoryDTO: Decodable {
            struct PullRequestDTO: Decodable {
                let headRefOid: String
            }
            let mergeCommitAllowed: Bool
            let squashMergeAllowed: Bool
            let rebaseMergeAllowed: Bool
            let viewerDefaultMergeMethod: String?
            let pullRequest: PullRequestDTO?
        }
        let repository: RepositoryDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

struct MergePullRequestDTO: Encodable {
    let mergeMethod: String
    let sha: String

    enum CodingKeys: String, CodingKey {
        case mergeMethod = "merge_method"
        case sha
    }
}

struct PullRequestPendingWorkflowsResponseDTO: Decodable {
    struct DataDTO: Decodable {
        struct RepositoryDTO: Decodable {
            struct PullRequestDTO: Decodable {
                let isCrossRepository: Bool
                let headRefOid: String
                let commits: CommitChecksConnectionDTO?
            }
            let pullRequest: PullRequestDTO?
        }
        let repository: RepositoryDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}
