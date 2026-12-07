import Foundation

// MARK: - PR Detail, Check Runs, & Comments DTOs

struct PullRequestDetailDTO: Decodable {
    struct RefDTO: Decodable {
        let ref: String
        let sha: String
    }

    let body: String?
    let mergeable: Bool?
    let mergeableState: String?
    let head: RefDTO
    let base: RefDTO

    enum CodingKeys: String, CodingKey {
        case body, mergeable, head, base
        case mergeableState = "mergeable_state"
    }
}

struct CheckRunsResponseDTO: Decodable {
    struct CheckRunDTO: Decodable {
        let name: String
        let status: String
        let conclusion: String?
        let detailsURL: String?
        let htmlURL: String?

        enum CodingKeys: String, CodingKey {
            case name, status, conclusion
            case detailsURL = "details_url"
            case htmlURL = "html_url"
        }
    }

    let checkRuns: [CheckRunDTO]

    enum CodingKeys: String, CodingKey {
        case checkRuns = "check_runs"
    }
}

struct IssueCommentDTO: Decodable {
    struct CommentUserDTO: Decodable {
        let login: String
        let type: String?
        let avatarURL: String?

        enum CodingKeys: String, CodingKey {
            case login, type
            case avatarURL = "avatar_url"
        }
    }

    let id: Int
    let user: CommentUserDTO?
    let body: String?
    let updatedAt: String
    let htmlURL: String?

    enum CodingKeys: String, CodingKey {
        case id, user, body
        case updatedAt = "updated_at"
        case htmlURL = "html_url"
    }
}

struct FocusedItemActorsResponseDTO: Decodable {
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

            struct PullRequestDTO: Decodable {
                let author: ActorDTO?
                let reviews: ReviewsDTO?
                let timelineItems: TimelineDTO?
            }

            struct IssueDTO: Decodable {
                let author: ActorDTO?
                let body: String?
                let timelineItems: TimelineDTO?
            }

            let pullRequest: PullRequestDTO?
            let issue: IssueDTO?
        }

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

            let id: String?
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
