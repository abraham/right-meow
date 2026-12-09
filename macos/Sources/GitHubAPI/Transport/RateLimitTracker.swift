package import Foundation

package struct RateLimitSnapshot: Equatable, Sendable {
    package let resource: String
    package let limit: Int?
    package let remaining: Int
    package let resetAt: Date?
    package let lastCost: Int?

    package init(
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

package struct RateLimitCooldown: Equatable, Sendable {
    package let resource: String
    package let until: Date
    package let reportedResetAt: Date?
    package let isSecondary: Bool

    package init(resource: String, until: Date, reportedResetAt: Date?, isSecondary: Bool) {
        self.resource = resource
        self.until = until
        self.reportedResetAt = reportedResetAt
        self.isSecondary = isSecondary
    }
}

/// Actor tracking REST (`X-RateLimit-*`) and GraphQL (`rateLimit`) budgets and active cooldown gates across resources.
package actor RateLimitTracker {
    package static let defaultFallbackCooldownSeconds: TimeInterval = 60

    private var budgets: [String: RateLimitSnapshot] = [:]
    private var cooldowns: [String: RateLimitCooldown] = [:]

    package init() {}

    package func recordRESTHeaders(_ headers: [String: String], now: Date = Date()) {
        let retryAfterSeconds = GitHubRequestExecutor.parseRetryAfterSeconds(headers: headers, now: now)
        let resource = (Self.header("X-RateLimit-Resource", in: headers) ?? "core").lowercased()
        let resetAt: Date?
        if let retryAfterSeconds {
            resetAt = now.addingTimeInterval(retryAfterSeconds)
        } else if let resetEpoch = Self.header("X-RateLimit-Reset", in: headers).flatMap(Double.init) {
            resetAt = Date(timeIntervalSince1970: resetEpoch)
        } else {
            resetAt = nil
        }

        guard let remainingStr = Self.header("X-RateLimit-Remaining", in: headers),
            let remaining = Int(remainingStr)
        else {
            if let retryAfterSeconds, retryAfterSeconds > 0 {
                recordRateLimited(
                    resource: resource,
                    resetAt: now.addingTimeInterval(retryAfterSeconds),
                    isSecondary: true,
                    now: now
                )
            }
            return
        }
        let limit = Self.header("X-RateLimit-Limit", in: headers).flatMap(Int.init)

        budgets[resource] = RateLimitSnapshot(
            resource: resource,
            limit: limit,
            remaining: remaining,
            resetAt: resetAt
        )

        if remaining == 0 {
            recordRateLimited(
                resource: resource,
                resetAt: resetAt,
                isSecondary: retryAfterSeconds != nil,
                now: now
            )
        } else if let existing = cooldowns[resource], existing.until <= now {
            cooldowns.removeValue(forKey: resource)
        }
    }

    package func recordGraphQL(cost: Int?, remaining: Int, resetAt: Date?, now: Date = Date()) {
        budgets["graphql"] = RateLimitSnapshot(
            resource: "graphql",
            limit: budgets["graphql"]?.limit,
            remaining: remaining,
            resetAt: resetAt,
            lastCost: cost
        )
        if remaining == 0 {
            recordRateLimited(resource: "graphql", resetAt: resetAt, isSecondary: false, now: now)
        } else if let existing = cooldowns["graphql"], existing.until <= now {
            cooldowns.removeValue(forKey: "graphql")
        }
    }

    /// Records an active cooldown gate for `resource` after receiving a primary or secondary rate-limit error.
    package func recordRateLimited(
        resource: String,
        resetAt: Date?,
        isSecondary: Bool,
        now: Date = Date()
    ) {
        let key = resource.lowercased()
        let until: Date
        if let resetAt {
            guard resetAt > now else {
                cooldowns.removeValue(forKey: key)
                return
            }
            until = resetAt
        } else {
            until = now.addingTimeInterval(Self.defaultFallbackCooldownSeconds)
        }

        if let existing = cooldowns[key], existing.until > until {
            cooldowns[key] = RateLimitCooldown(
                resource: key,
                until: existing.until,
                reportedResetAt: existing.reportedResetAt ?? resetAt,
                isSecondary: existing.isSecondary || isSecondary
            )
            return
        }
        cooldowns[key] = RateLimitCooldown(
            resource: key,
            until: until,
            reportedResetAt: resetAt,
            isSecondary: isSecondary
        )
    }

    /// Returns the active cooldown for `resource` if requests should be short-circuited at `now`.
    package func activeCooldown(for resource: String, now: Date = Date()) -> RateLimitCooldown? {
        let key = resource.lowercased()
        if let cooldown = cooldowns[key] {
            if cooldown.until > now {
                return cooldown
            }
            cooldowns.removeValue(forKey: key)
        }
        if let snap = budgets[key], snap.remaining == 0, let resetAt = snap.resetAt, resetAt > now {
            return RateLimitCooldown(resource: key, until: resetAt, reportedResetAt: resetAt, isSecondary: false)
        }
        return nil
    }

    package func snapshot(for resource: String) -> RateLimitSnapshot? {
        budgets[resource.lowercased()]
    }

    package func isLowBudget(resource: String, threshold: Int = 100) -> Bool {
        guard let snap = budgets[resource.lowercased()] else { return false }
        return snap.remaining < threshold
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
