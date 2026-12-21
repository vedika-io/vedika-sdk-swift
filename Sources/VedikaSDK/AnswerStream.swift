import Foundation

/// One option of an `AskQuestion`. `label` is also the text to send back.
public struct AskOption: Decodable, Equatable, Sendable {
    public let label: String
    public let description: String?
    public let recommended: Bool?
    public let preview: String?
}

/// One question the model asks the user.
public struct AskQuestion: Decodable, Equatable, Sendable {
    public let id: String
    /// Short chip label.
    public let header: String
    public let question: String
    public let multiSelect: Bool?
    public let options: [AskOption]

    enum CodingKeys: String, CodingKey {
        case id, header, question, options
        case multiSelect = "multi_select"
    }
}

/// The model's question to the user. Show it, then send the pick with
/// `replyToAskUser` on the same conversation.
public struct AskUser: Decodable, Equatable, Sendable {
    public let callId: String
    public let questions: [AskQuestion]

    enum CodingKeys: String, CodingKey {
        case callId = "call_id"
        case questions
    }
}

/// One named frame of the answer stream.
public struct VedikaStreamEvent {
    /// A new frame name arrives as `unknown`, never as an error.
    public enum Kind: String {
        case started
        case stageCompleted = "stage_completed"
        case progress
        case clause
        case askUser = "ask_user"
        case completed
        case billingCompleted = "billing_completed"
        case billingError = "billing_error"
        case dataSources = "data_sources"
        case error
        case unknown
    }

    public let kind: Kind
    /// The frame name as the server sent it.
    public let name: String
    /// The decoded JSON object, or the raw text when it is not one.
    public let data: Any
    /// The question of an `ask_user` frame.
    public let askUser: AskUser?

    /// What to print for this event, or nil when there is nothing: the next piece of
    /// the answer with the space or line break in front of it, or the whole answer when
    /// it came in one piece. Printing the `text` of every event prints the answer.
    public internal(set) var text: String?

    init(name: String, raw: String) {
        self.name = name
        let bytes = Data(raw.utf8)
        guard let json = try? JSONSerialization.jsonObject(with: bytes) else {
            kind = .unknown
            data = raw
            askUser = nil
            return
        }
        data = json
        let known = Kind(rawValue: name) ?? .unknown
        let ask = known == .askUser ? try? JSONDecoder().decode(AskUser.self, from: bytes) : nil
        askUser = ask
        kind = known == .askUser && ask == nil ? .unknown : known
    }
}

/// What a finished stream amounts to.
public struct VedikaAnswer {
    public let answer: String
    /// Pass this back to continue the conversation.
    public let conversationId: String?
    /// Set when the model asked the user a question instead of finishing.
    public let askUser: AskUser?
    /// The whole `completed` frame.
    public let completed: [String: Any]
    public let billing: [String: Any]?
}

/// An answer stream that stopped before it was complete. The call may have been
/// charged, so do not send the question again without checking.
public final class VedikaStreamCutError: VedikaApiError {
    /// The text received before the cut.
    public let partialAnswer: String

    public init(_ message: String, partialAnswer: String = "") {
        self.partialAnswer = partialAnswer
        super.init(message)
    }
}

extension AsyncThrowingStream where Element == VedikaStreamEvent, Failure == Error {
    /// Reads to the end and returns the answer. Throws `VedikaApiError` on an
    /// `error` frame and `VedikaStreamCutError` when the stream ends before
    /// `completed`.
    public func finalAnswer(onEvent: ((VedikaStreamEvent) -> Void)? = nil) async throws -> VedikaAnswer {
        var clauses = ""
        var completed: [String: Any]?
        var billing: [String: Any]?
        var ask: AskUser?
        do {
            for try await event in self {
                onEvent?(event)
                let map = event.data as? [String: Any]
                switch event.kind {
                case .clause: clauses += event.text ?? ""
                case .askUser: ask = event.askUser
                case .billingCompleted: billing = map
                case .completed: completed = map
                case .error:
                    let status = (map?["statusCode"] ?? map?["status"]) as? NSNumber
                    throw VedikaApiError(
                        map?["message"] as? String ?? map?["error"] as? String ?? "The stream ended with an error",
                        statusCode: status?.intValue, body: map)
                default: break
                }
            }
        } catch let cut as VedikaStreamCutError {
            throw VedikaStreamCutError(cut.message, partialAnswer: clauses)
        }
        try Task.checkCancellation()
        guard let completed else {
            throw VedikaStreamCutError("The stream ended before the answer was complete.", partialAnswer: clauses)
        }
        return VedikaAnswer(
            answer: completed["response"] as? String ?? clauses,
            conversationId: completed["conversationId"] as? String,
            askUser: ask, completed: completed, billing: billing)
    }
}

/// Splits server-sent event lines into frames.
private struct FrameReader {
    private var name = ""
    private var data: [String] = []
    private var answering = false

    private mutating func event() -> VedikaStreamEvent {
        var event = VedikaStreamEvent(name: name.isEmpty ? "message" : name, raw: data.joined(separator: "\n"))
        let map = event.data as? [String: Any]
        if event.kind == .clause, let text = map?["text"] as? String {
            // The API names the separator only when it is not one space.
            event.text = (map?["gap"] as? String ?? (answering ? " " : "")) + text
            answering = true
        } else if event.kind == .completed, !answering {
            // A short answer comes whole, with no clause before it.
            event.text = map?["response"] as? String
        }
        return event
    }

    mutating func take(_ line: String) -> VedikaStreamEvent? {
        if line.isEmpty {
            defer {
                name = ""
                data = []
            }
            return data.isEmpty ? nil : event()
        }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        if parts[0] == "data" { data.append(value) }
        if parts[0] == "event" { name = value }
        return nil
    }
}

extension VedikaClient {
    /// The most photos one question takes.
    public static let maxQuestionImages = 5

    /// A photo for `images`, as the base64 the API takes: JPEG, PNG, WebP or
    /// GIF, 5 MB or smaller. HEIC is refused by the API, so send a JPEG or PNG.
    public static func encodeImage(_ data: Data) throws -> String {
        guard !data.isEmpty else {
            throw VedikaApiError("The photo is empty", body: ["code": "IMAGE_INPUT_INVALID"])
        }
        return data.base64EncodedString()
    }

    private func questionBody(
        _ question: String, birthDetails: [String: Any], language: String?, conversationId: String?,
        system: String?, speed: String?, images: [String]
    ) throws -> [String: Any] {
        guard images.count <= Self.maxQuestionImages else {
            throw VedikaApiError("Send at most \(Self.maxQuestionImages) images per question")
        }
        var body: [String: Any] = ["question": question, "birthDetails": birthDetails]
        if let language { body["language"] = language }
        if let conversationId { body["conversationId"] = conversationId }
        if let system { body["system"] = system }
        if let speed { body["speed"] = speed }
        if !images.isEmpty { body["images"] = images }
        return body
    }

    /// Ask and wait for the whole answer. `images` are base64, data URIs or
    /// public https URLs and need `speed: "pro-ultra"`; a refused photo is not
    /// charged and carries an `IMAGE_INPUT_*` code on the error.
    public func ask(
        _ question: String, birthDetails: [String: Any], language: String? = nil,
        conversationId: String? = nil, system: String? = nil, speed: String? = nil, images: [String] = []
    ) async throws -> [String: Any] {
        let body = try questionBody(
            question, birthDetails: birthDetails, language: language, conversationId: conversationId,
            system: system, speed: speed, images: images)
        return try await post("/api/v1/astrology/query", body: body)
    }

    /// Ask and read the answer as named events. A streamed question is never
    /// sent a second time.
    public func streamQuestion(
        _ question: String, birthDetails: [String: Any], language: String? = nil,
        conversationId: String? = nil, system: String? = nil, speed: String? = nil, images: [String] = []
    ) -> AsyncThrowingStream<VedikaStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body = try self.questionBody(
                        question, birthDetails: birthDetails, language: language,
                        conversationId: conversationId, system: system, speed: speed, images: images)
                    try await self.readEvents("/api/v1/astrology/query/stream", body: body) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch let error as VedikaApiError {
                    continuation.finish(throwing: error)
                } catch {
                    // The transport error can name the request, so it is not passed on.
                    continuation.finish(
                        throwing: Task.isCancelled
                            ? CancellationError()
                            : VedikaStreamCutError("The connection dropped before the stream finished."))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Answer an `ask_user` question: the picked label(s), or the user's own
    /// words, sent as the next turn of `conversationId`.
    public func replyToAskUser(
        _ picks: [String], conversationId: String, birthDetails: [String: Any],
        language: String? = nil, system: String? = nil, speed: String? = nil
    ) -> AsyncThrowingStream<VedikaStreamEvent, Error> {
        let text = picks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        if text.isEmpty {
            return AsyncThrowingStream { $0.finish(throwing: VedikaApiError("Pick at least one option label")) }
        }
        return streamQuestion(
            text, birthDetails: birthDetails, language: language,
            conversationId: conversationId, system: system, speed: speed)
    }

    private func readEvents(
        _ path: String, body: [String: Any], emit: (VedikaStreamEvent) -> Void
    ) async throws {
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers() { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        // An answer outlives the ordinary request timeout: allow 120 s of
        // silence and 10 minutes in all. Redirects stay refused.
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = max(config.timeout, 120)
        settings.timeoutIntervalForResource = max(config.timeout, 600)
        let session = URLSession(configuration: settings, delegate: redirectDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw VedikaApiError("Invalid response (not HTTP)")
        }
        if !(200..<300).contains(http.statusCode) {
            var refusal = Data()
            for try await byte in bytes where refusal.count < 65_536 { refusal.append(byte) }
            _ = try handleResponse(http, data: refusal)
        }
        // `bytes.lines` drops blank lines, which end each frame, so split here.
        var reader = FrameReader()
        var line: [UInt8] = []
        var afterReturn = false
        for try await byte in bytes {
            if afterReturn {
                afterReturn = false
                if byte == 10 { continue }
            }
            if byte == 10 || byte == 13 {
                afterReturn = byte == 13
                if let event = reader.take(String(decoding: line, as: UTF8.self)) { emit(event) }
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
            }
        }
    }
}
