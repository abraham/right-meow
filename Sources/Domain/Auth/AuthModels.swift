package import Foundation

package struct AuthenticatedUser: Codable, Equatable, Sendable {
    package let login: String
    package let displayName: String?
    package let avatarURL: URL?

    package init(login: String, displayName: String? = nil, avatarURL: URL? = nil) {
        self.login = login
        self.displayName = displayName
        self.avatarURL = avatarURL
    }
}

package struct AuthSession: Codable, Equatable, Sendable {
    package let accessToken: String
    package let user: AuthenticatedUser
    package let scopes: [String]
    package let createdAt: Date

    package init(accessToken: String, user: AuthenticatedUser, scopes: [String], createdAt: Date = Date()) {
        self.accessToken = accessToken
        self.user = user
        self.scopes = scopes
        self.createdAt = createdAt
    }
}

package struct DeviceCodeChallenge: Equatable, Sendable {
    package let deviceCode: String
    package let userCode: String
    package let verificationURI: URL
    package let expiresAt: Date
    package let pollIntervalSeconds: TimeInterval

    package init(
        deviceCode: String,
        userCode: String,
        verificationURI: URL,
        expiresAt: Date,
        pollIntervalSeconds: TimeInterval
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.expiresAt = expiresAt
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}

package enum DevicePollStatus: Equatable, Sendable {
    case waiting
    case expired
    case denied
    case failed(String)
}

package enum AuthFailureReason: Equatable, Sendable {
    case tokenExpiredOrRevoked
    case ssoRequired(organization: String?)
}

package enum AuthState: Equatable, Sendable {
    case unknown
    case signedOut
    case verifyingDevice(DeviceCodeChallenge, pollStatus: DevicePollStatus)
    case signedIn(AuthenticatedUser)
    case reauthenticationRequired(previousUser: AuthenticatedUser, reason: AuthFailureReason)
}
