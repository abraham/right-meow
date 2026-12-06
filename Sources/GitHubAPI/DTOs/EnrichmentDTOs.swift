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
