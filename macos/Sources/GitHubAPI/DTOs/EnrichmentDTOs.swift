import Foundation

// MARK: - Focused PR / Issue GraphQL DTOs

struct FocusedItemResponseDTO: Decodable {
    struct DataDTO: Decodable {
        struct RepositoryDTO: Decodable {
            struct ReviewsDTO: Decodable {
                struct ReviewNodeDTO: Decodable {
                    let author: ActorDTO?
                }
                let nodes: [ReviewNodeDTO?]
            }

            struct TimelineDTO: Decodable {
                struct EventDTO: Decodable {
                    struct TargetDTO: Decodable {
                        let typeName: String?
                        let login: String?
                        let slug: String?

                        enum CodingKeys: String, CodingKey {
                            case typeName = "__typename"
                            case login
                            case slug
                        }
                    }

                    let typeName: String?
                    let actor: ActorDTO?
                    let requestedReviewer: TargetDTO?
                    let assignee: TargetDTO?

                    enum CodingKeys: String, CodingKey {
                        case typeName = "__typename"
                        case actor
                        case requestedReviewer
                        case assignee
                    }
                }
                let nodes: [EventDTO?]
            }

            struct CommentsDTO: Decodable {
                struct CommentDTO: Decodable {
                    let databaseId: Int?
                    let body: String?
                    let updatedAt: String?
                    let url: String?
                    let author: ActorDTO?
                }
                let nodes: [CommentDTO?]
            }

            struct CommitsDTO: Decodable {
                struct CommitNodeDTO: Decodable {
                    struct CommitDTO: Decodable {
                        struct RollupDTO: Decodable {
                            struct ContextsDTO: Decodable {
                                /// A `CheckRun` (fields set) or a `StatusContext` (fields nil).
                                struct ContextDTO: Decodable {
                                    let name: String?
                                    let status: String?
                                    let conclusion: String?
                                    let detailsUrl: String?
                                    let url: String?
                                }
                                let nodes: [ContextDTO?]
                            }
                            let contexts: ContextsDTO?
                        }
                        let statusCheckRollup: RollupDTO?
                    }
                    let commit: CommitDTO?
                }
                let nodes: [CommitNodeDTO?]
            }

            struct PullRequestDTO: Decodable {
                let body: String?
                let headRefName: String?
                let baseRefName: String?
                let headRefOid: String?
                let mergeable: String?
                let mergeStateStatus: String?
                let author: ActorDTO?
                let commits: CommitsDTO?
                let comments: CommentsDTO?
                let reviews: ReviewsDTO?
                let timelineItems: TimelineDTO?
            }

            struct IssueDTO: Decodable {
                let author: ActorDTO?
                let body: String?
                let comments: CommentsDTO?
                let timelineItems: TimelineDTO?
            }

            let pullRequest: PullRequestDTO?
            let issue: IssueDTO?
        }

        let rateLimit: GraphQLRateLimitDTO?
        let repository: RepositoryDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

// MARK: - Repo Copilot Capability GraphQL DTOs

struct RepoCopilotCapabilityGraphQLResponseDTO: Decodable {
    struct DataDTO: Decodable {
        struct RepositoryDTO: Decodable {
            struct BranchRefDTO: Decodable {
                let name: String
            }
            struct SuggestedActorsDTO: Decodable {
                struct ActorNodeDTO: Decodable {
                    let login: String?
                    let typeName: String?
                    let id: String?

                    enum CodingKeys: String, CodingKey {
                        case login, id
                        case typeName = "__typename"
                    }
                }
                let nodes: [ActorNodeDTO?]
            }
            struct CustomAgentsTreeDTO: Decodable {
                struct EntryDTO: Decodable {
                    let name: String
                }
                let entries: [EntryDTO]?
            }

            let defaultBranchRef: BranchRefDTO?
            let suggestedActors: SuggestedActorsDTO?
            let customAgentsTree: CustomAgentsTreeDTO?
        }

        let repository: RepositoryDTO?
    }

    let data: DataDTO?
    let errors: [GraphQLResponseErrorDTO]?
}

// MARK: - Workspace Repos & Branches REST DTOs

struct RepositorySummaryDTO: Decodable {
    struct OwnerDTO: Decodable {
        let login: String
    }

    let name: String
    let owner: OwnerDTO
    let defaultBranch: String?
    let isPrivate: Bool
    let archived: Bool?
    let pushedAt: String?

    enum CodingKeys: String, CodingKey {
        case name, owner, archived
        case defaultBranch = "default_branch"
        case isPrivate = "private"
        case pushedAt = "pushed_at"
    }
}

struct BranchSummaryDTO: Decodable {
    let name: String
}
