import Foundation

/// Summarizes a GraphQL response for the Activity Log so request size and cost can be compared per operation.
enum GraphQLTraceMetrics {
    /// `10 nodes, cost 1`, `cost 1` when the response has no node lists, or `nil` for non-JSON bodies.
    static func summary(of body: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let data = root["data"] as? [String: Any]
        else { return nil }

        var nodeCount: Int?
        for (key, value) in data where key != "rateLimit" {
            if let nodes = value as? [Any] {
                nodeCount = (nodeCount ?? 0) + nodes.filter { !($0 is NSNull) }.count
            } else if let connection = value as? [String: Any], let nodes = connection["nodes"] as? [Any] {
                nodeCount = (nodeCount ?? 0) + nodes.filter { !($0 is NSNull) }.count
            }
        }
        let cost = (data["rateLimit"] as? [String: Any])?["cost"] as? Int

        var parts: [String] = []
        if let nodeCount {
            parts.append(nodeCount == 1 ? "1 node" : "\(nodeCount) nodes")
        }
        if let cost {
            parts.append("cost \(cost)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
