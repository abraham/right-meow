/// When an issue/PR field must be refetched (docs/github-fetch-redesign.md §4). Shared by `GitHubAPI` (which fields
/// a request selects) and `Storage` (which cached columns a write replaces, with a fetched-at time per tier).
package enum FieldTier: Int, Comparable, CaseIterable, Sendable {
    /// Discovery: which items exist and whether they changed.
    case identity
    /// Changes advance `updatedAt`, so refetch only when `updatedAt` moves.
    case content
    /// Changes don't advance `updatedAt` (CI results, mergeability, thread resolution, blockers): refetch on a TTL.
    case volatile
    /// Rarely changes and also doesn't advance `updatedAt` (Projects Status, permissions, parent chain): long TTL.
    case slowMetadata

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
