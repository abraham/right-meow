import Foundation

/// Deterministic redactor stripping tokens, credentials, and private keys before persistence or logging.
package enum SecretRedactor {
    private static let patterns: [String] = [
        // PEM private key blocks
        #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
        // GitHub tokens (classic, OAuth, user-to-server, installation, refresh, fine-grained)
        #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b"#,
        #"\bgithub_pat_[A-Za-z0-9_]{16,}\b"#,
        // Authorization headers
        #"(?i)(Authorization\s*:\s*(?:Bearer|Basic|token)\s+)[^\s,;\"']+"#,
        #"(?i)\b(Bearer\s+)[A-Za-z0-9._\-]{12,}"#,
        // Query/JSON secret params (`key=value`, `key: value`, `"key":"value"`)
        #"(?i)((?:access_token|refresh_token|device_code|api_key|client_secret|password|passwd|secret|token)[\"']?\s*[=:]\s*[\"']?)[^\s&\"',}]+"#,
        // Passwords embedded in URLs (`scheme://user:password@host`)
        #"(?i)(\b[a-z][a-z0-9+.\-]*://[^\s/:@]+:)[^\s/@]+(?=@)"#,
        // JWTs
        #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#,
        // AWS Access Key IDs & OpenAI/Slack-style keys
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bxox[baprs]-[A-Za-z0-9\-]{10,}\b"#,
    ]

    package static func redact(_ input: String) -> String {
        var result = input
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                continue
            }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            if regex.numberOfCaptureGroups >= 1 {
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: range,
                    withTemplate: "$1[REDACTED]"
                )
            } else {
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: range,
                    withTemplate: "[REDACTED]"
                )
            }
        }
        return result
    }
}
