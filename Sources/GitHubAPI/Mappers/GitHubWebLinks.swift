package import Foundation

/// github.com pages for REST operations, used to link Activity Log entries.
package enum GitHubWebLinks {
    /// Maps a trace operation such as `PUT /repos/acme/api/pulls/418/merge` to the page it touched
    /// (`https://github.com/acme/api/pull/418`). Returns `nil` for GraphQL, notifications, and anything else
    /// without a repository page.
    package static func webURL(forOperation operation: String) -> URL? {
        let parts = operation.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let path = parts[1].split(separator: "?", maxSplits: 1).first else { return nil }
        var segments = path.split(separator: "/").map(String.init)
        if segments.first == "agents" {
            segments.removeFirst()  // POST /agents/repos/{owner}/{repo}/tasks
        }
        guard segments.count >= 3, segments[0] == "repos",
            isSafeNameSegment(segments[1]), isSafeNameSegment(segments[2])
        else {
            return nil
        }
        var page = "\(segments[1])/\(segments[2])"
        if segments.count >= 5 {
            let resource = segments[3]
            let identifier = segments[4]
            switch resource {
            case "pulls" where Int(identifier) != nil:
                page += "/pull/\(identifier)"
            case "issues" where Int(identifier) != nil:
                page += "/issues/\(identifier)"
            case "commits" where identifier.allSatisfy(\.isHexDigit):
                page += "/commit/\(identifier)"
            case "actions" where segments.count >= 6 && identifier == "runs" && Int(segments[5]) != nil:
                page += "/actions/runs/\(segments[5])"
            default:
                break
            }
        }
        return URL(string: "https://github.com/\(page)")
    }

    /// Owner and repository names only use letters, digits, `-`, `_`, and `.`.
    private static func isSafeNameSegment(_ segment: String) -> Bool {
        !segment.isEmpty && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}
