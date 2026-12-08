package import Foundation

/// One dispatched Server-Sent Events (SSE) frame per WHATWG HTML §9.2.6.
package struct SSEFrame: Equatable, Sendable {
    /// Stream's last event ID when this frame was dispatched (persists across frames without an `id` field).
    package let id: String
    /// Event type, defaulting to `"message"` when omitted or empty.
    package let event: String
    /// Payload data; multiple `data:` fields in one frame are joined with `"\n"`.
    package let data: String

    package init(id: String = "", event: String = "message", data: String) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// Items produced while parsing an SSE byte stream.
package enum SSEStreamItem: Equatable, Sendable {
    /// Comment line (`: ...`), commonly used for keep-alive heartbeats, with leading `:` and one optional space stripped.
    case comment(String)
    /// Complete event frame dispatched on a blank line.
    case frame(SSEFrame)
}

package enum SSEParserError: Error, LocalizedError, Equatable, Sendable {
    case lineTooLong(maxBytes: Int)

    package var errorDescription: String? {
        switch self {
        case .lineTooLong(let maxBytes):
            return "SSE stream exceeded maximum line length of \(maxBytes) bytes."
        }
    }
}

/// Incremental WHATWG HTML §9.2.5 / §9.2.6 Server-Sent Events parser.
/// Handles `\r\n`, `\n`, and `\r` line endings across arbitrary chunk boundaries, strips a leading UTF-8 BOM,
/// caps individual line lengths, reports comment heartbeats, and discards unterminated trailing frames on EOF.
package struct SSEFrameParser: Sendable {
    /// Caps a single SSE line at 64 KiB, matching GitHub CLI's stream reader.
    package static let defaultMaxLineBytes = 64 * 1024

    private let maxLineBytes: Int
    private var lineBytes: [UInt8] = []
    private var skipNextLF = false
    private var hasProcessedFirstLine = false
    private var lastEventID = ""
    private var eventType = ""
    private var dataLines: [String] = []
    private var frameHasInvalidUTF8 = false

    package init(maxLineBytes: Int = defaultMaxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    /// Feeds raw bytes from the stream and returns every comment or dispatched frame completed by this chunk.
    package mutating func feed(_ chunk: Data) throws -> [SSEStreamItem] {
        var emitted: [SSEStreamItem] = []

        for byte in chunk {
            if skipNextLF {
                skipNextLF = false
                if byte == 0x0A {
                    continue
                }
            }

            if byte == 0x0D {
                if let item = processLine() {
                    emitted.append(item)
                }
                skipNextLF = true
                continue
            }

            if byte == 0x0A {
                if let item = processLine() {
                    emitted.append(item)
                }
                continue
            }

            if lineBytes.count >= maxLineBytes {
                throw SSEParserError.lineTooLong(maxBytes: maxLineBytes)
            }
            lineBytes.append(byte)
        }

        return emitted
    }

    /// Completes parsing at EOF. Per WHATWG §9.2.6, any pending frame without a terminating blank line is discarded.
    package mutating func finish() {
        lineBytes.removeAll(keepingCapacity: false)
        skipNextLF = false
        eventType = ""
        dataLines.removeAll(keepingCapacity: false)
        frameHasInvalidUTF8 = false
    }

    /// Transforms an async byte-chunk stream into parsed SSE items.
    package static func parse(
        _ chunks: AsyncThrowingStream<Data, any Error>,
        maxLineBytes: Int = defaultMaxLineBytes
    ) -> AsyncThrowingStream<SSEStreamItem, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SSEFrameParser(maxLineBytes: maxLineBytes)
                do {
                    for try await chunk in chunks {
                        let items = try parser.feed(chunk)
                        for item in items {
                            continuation.yield(item)
                        }
                    }
                    parser.finish()
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private mutating func processLine() -> SSEStreamItem? {
        defer { lineBytes.removeAll(keepingCapacity: true) }

        var slice = lineBytes[...]
        if !hasProcessedFirstLine {
            hasProcessedFirstLine = true
            // Strip UTF-8 BOM (EF BB BF) from the start of the stream if present.
            if slice.count >= 3,
                slice[slice.startIndex] == 0xEF,
                slice[slice.index(after: slice.startIndex)] == 0xBB,
                slice[slice.index(slice.startIndex, offsetBy: 2)] == 0xBF
            {
                slice = slice.dropFirst(3)
            }
        }

        // Blank line dispatches the accumulated frame (or clears event type if no data was buffered).
        if slice.isEmpty {
            defer {
                eventType = ""
                dataLines.removeAll(keepingCapacity: true)
                frameHasInvalidUTF8 = false
            }
            guard !dataLines.isEmpty, !frameHasInvalidUTF8 else {
                return nil
            }
            let resolvedEvent = eventType.isEmpty ? "message" : eventType
            return .frame(
                SSEFrame(
                    id: lastEventID,
                    event: resolvedEvent,
                    data: dataLines.joined(separator: "\n")
                )
            )
        }

        guard let line = String(bytes: slice, encoding: .utf8) else {
            frameHasInvalidUTF8 = true
            return nil
        }

        // Comment line (leading colon) — ignore per spec, report for heartbeat tracking.
        if line.hasPrefix(":") {
            var comment = line.dropFirst()
            if comment.first == " " {
                comment = comment.dropFirst()
            }
            return .comment(String(comment))
        }

        let field: Substring
        var value: Substring
        if let colonIndex = line.firstIndex(of: ":") {
            field = line[..<colonIndex]
            value = line[line.index(after: colonIndex)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event":
            eventType = String(value)
        case "data":
            dataLines.append(String(value))
        case "id":
            if !value.unicodeScalars.contains("\0") {
                lastEventID = String(value)
            }
        case "retry":
            break
        default:
            break
        }
        return nil
    }
}
