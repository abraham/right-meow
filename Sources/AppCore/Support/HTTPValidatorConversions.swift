import Foundation
import GitHubAPI
import Storage

extension HTTPValidator {
    /// The request-side validator sent to GitHub, rebuilt from a persisted record.
    init(_ record: HTTPValidatorRecord) {
        self.init(
            cacheKey: record.cacheKey,
            etag: record.etag,
            lastModified: record.lastModified,
            pollIntervalSeconds: record.pollIntervalSeconds,
            fetchedAt: record.fetchedAt,
            nextEligibleAt: record.nextEligibleAt
        )
    }
}

extension HTTPValidatorRecord {
    /// Persists a validator returned by GitHub under the given cache slice.
    init(
        _ validator: HTTPValidator,
        cacheKey: String,
        scopeKey: String,
        sourceKind: SourceKind,
        requestFingerprint: String
    ) {
        self.init(
            cacheKey: cacheKey,
            scopeKey: scopeKey,
            sourceKind: sourceKind,
            requestFingerprint: requestFingerprint,
            etag: validator.etag,
            lastModified: validator.lastModified,
            pollIntervalSeconds: validator.pollIntervalSeconds,
            fetchedAt: validator.fetchedAt,
            nextEligibleAt: validator.nextEligibleAt
        )
    }

    /// Same validator after a `304 Not Modified`: only the fetch time and next eligible poll move forward.
    func refreshed(at fetchedAt: Date, pollInterval: TimeInterval) -> HTTPValidatorRecord {
        HTTPValidatorRecord(
            cacheKey: cacheKey,
            scopeKey: scopeKey,
            sourceKind: sourceKind,
            requestFingerprint: requestFingerprint,
            etag: etag,
            lastModified: lastModified,
            pollIntervalSeconds: pollIntervalSeconds,
            fetchedAt: fetchedAt,
            nextEligibleAt: fetchedAt.addingTimeInterval(pollInterval),
            rateLimitRemaining: rateLimitRemaining,
            rateLimitResetAt: rateLimitResetAt
        )
    }
}
