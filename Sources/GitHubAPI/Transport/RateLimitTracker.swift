public import Foundation

public struct RateLimitSnapshot: Equatable, Sendable {
    public let resource: String
    public let limit: Int?
    public let remaining: Int
    public let resetAt: Date?
    public let lastCost: Int?

    public init(
        resource: String,
        limit: Int? = nil,
        remaining: Int,
        resetAt: Date? = nil,
        lastCost: Int? = nil
    ) {
        self.resource = resource
        self.limit = limit
        self.remaining = remaining
        self.resetAt = resetAt
        self.lastCost = lastCost
    }
}

/// Actor tracking REST (`X-RateLimit-*`) and GraphQL (`rateLimit`) budgets across resources.
public actor RateLimitTracker {
    private var budgets: [String: RateLimitSnapshot] = [:]

    public init() {}

    public func recordRESTHeaders(_ headers: [String: String], now: Date = Date()) {
        guard let remainingStr = Self.header("X-RateLimit-Remaining", in: headers),
              let remaining = Int(remainingStr)
        else {
            return
        }
        let resource = (Self.header("X-RateLimit-Resource", in: headers) ?? "core").lowercased()
        let limit = Self.header("X-RateLimit-Limit", in: headers).flatMap(Int.init)
        let resetAt: Date?
        if let retryAfter = Self.header("Retry-After", in: headers).flatMap(Double.init) {
            resetAt = now.addingTimeInterval(retryAfter)
        } else if let resetEpoch = Self.header("X-RateLimit-Reset", in: headers).flatMap(Double.init) {
            resetAt = Date(timeIntervalSince1970: resetEpoch)
        } else {
            resetAt = nil
        }

        budgets[resource] = RateLimitSnapshot(
            resource: resource,
            limit: limit,
            remaining: remaining,
            resetAt: resetAt
        )
    }

    public func recordGraphQL(cost: Int?, remaining: Int, resetAt: Date?) {
        budgets["graphql"] = RateLimitSnapshot(
            resource: "graphql",
            limit: budgets["graphql"]?.limit,
            remaining: remaining,
            resetAt: resetAt,
            lastCost: cost
        )
    }

    public func snapshot(for resource: String) -> RateLimitSnapshot? {
        budgets[resource.lowercased()]
    }

    public func isLowBudget(resource: String, threshold: Int = 100) -> Bool {
        guard let snap = budgets[resource.lowercased()] else { return false }
        return snap.remaining < threshold
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
