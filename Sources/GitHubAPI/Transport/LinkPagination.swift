package import Foundation

package enum LinkPagination {
    /// Parses an RFC 8288 `Link` header and returns the URL for `rel="next"`, if present.
    package static func nextURL(from linkHeader: String?) -> URL? {
        guard let linkHeader, !linkHeader.isEmpty else { return nil }
        let parts = linkHeader.split(separator: ",")
        for part in parts {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let urlSegment = segments.first,
                  urlSegment.hasPrefix("<"),
                  urlSegment.hasSuffix(">")
            else {
                continue
            }
            let hasNextRel = segments.dropFirst().contains { seg in
                seg == #"rel="next""# || seg == "rel=next"
            }
            if hasNextRel {
                let raw = String(urlSegment.dropFirst().dropLast())
                return URL(string: raw)
            }
        }
        return nil
    }
}
