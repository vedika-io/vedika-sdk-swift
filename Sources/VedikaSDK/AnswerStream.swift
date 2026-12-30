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
        case chart
        case card
        case file
        /// A piece of your tool's input as it is written. Run calls only from `toolUse`.
        case toolUseDelta = "tool_use_delta"
        case webSearch = "web_search"
        case toolUse = "tool_use"
        case answerLimited = "answer_limited"
        case thinkingSummary = "thinking_summary"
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

/// What an answer amounts to, streamed or not.
public struct VedikaAnswer {
    public let answer: String
    /// Pass this back to continue the conversation.
    public let conversationId: String?
    /// Set when the model asked the user a question instead of finishing.
    public let askUser: AskUser?
    /// The whole `completed` frame of a stream, or the whole reply of `ask`.
    public let completed: [String: Any]
    public let billing: [String: Any]?
    /// Set when the model called your tools instead of finishing.
    public internal(set) var toolCalls: VedikaToolCalls?
    /// The pictures the turn drew, when the question set `show`.
    public internal(set) var charts: [VedikaChart] = []
    /// The results the turn chose to show, when the question set `show`.
    public internal(set) var cards: [VedikaCard] = []
    /// The finished files the model wrote with code; see `downloadFile`.
    public internal(set) var files: [VedikaAnswerFile] = []
    /// What a web search found and cost.
    public internal(set) var webSearch: VedikaWebSearch?
    /// Set when the answer was written at a limit, such as `time` or `length`.
    public internal(set) var limitedReason: String?
    /// The note on how the model reasoned, when the question asked for it. Only a
    /// stream gives it.
    public internal(set) var thinkingSummary: String?

    static func limitReason(_ json: Any?) -> String? {
        let reason = (json as? [String: Any])?["reason"] as? String
        return reason?.isEmpty == false ? reason : nil
    }
}

extension VedikaAnswer {
    /// The reply of `ask`, with the same fields as a streamed answer. A part beside
    /// the words that cannot be read is left out; the words stay.
    public init(response: [String: Any]) {
        self.init(
            answer: response["response"] as? String ?? "",
            conversationId: response["conversationId"] as? String,
            askUser: AskUser(json: response["askUser"]),
            completed: response,
            billing: response["billing"] as? [String: Any])
        toolCalls = VedikaToolCalls(json: response)
        charts = (response["charts"] as? [Any] ?? []).compactMap { VedikaChart(json: $0) }
        cards = (response["cards"] as? [Any] ?? []).compactMap { VedikaCard(json: $0) }
        files = (response["files"] as? [Any] ?? []).compactMap { VedikaAnswerFile(json: $0) }
        webSearch = VedikaWebSearch(json: response["webSearch"])
        limitedReason = Self.limitReason(response["answerLimited"])
    }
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
        var calls: VedikaToolCalls?
        var charts: [VedikaChart] = []
        var cards: [VedikaCard] = []
        var files: [VedikaAnswerFile] = []
        var web: VedikaWebSearch?
        var limited: String?
        var thinking: String?
        do {
            for try await event in self {
                onEvent?(event)
                let map = event.data as? [String: Any]
                switch event.kind {
                case .clause: clauses += event.text ?? ""
                case .askUser: ask = event.askUser
                case .toolUse: calls = VedikaToolCalls(json: event.data) ?? calls
                case .chart: if let chart = VedikaChart(json: event.data) { charts.append(chart) }
                case .card: if let card = VedikaCard(json: event.data) { cards.append(card) }
                case .file: if let file = VedikaAnswerFile(json: event.data) { files.append(file) }
                case .webSearch: web = VedikaWebSearch(json: event.data) ?? web
                case .answerLimited: limited = VedikaAnswer.limitReason(event.data) ?? limited
                case .thinkingSummary: thinking = map?["text"] as? String ?? thinking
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
        // What an event carried wins over the same field of the `completed` frame.
        let done = VedikaAnswer(response: completed)
        return VedikaAnswer(
            answer: completed["response"] as? String ?? clauses,
            conversationId: done.conversationId,
            askUser: ask ?? done.askUser, completed: completed, billing: billing,
            toolCalls: calls ?? done.toolCalls,
            charts: charts.isEmpty ? done.charts : charts,
            cards: cards.isEmpty ? done.cards : cards,
            files: files.isEmpty ? done.files : files,
            webSearch: web ?? done.webSearch,
            limitedReason: limited ?? done.limitedReason,
            thinkingSummary: thinking)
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
    public static let maxQuestionImages = 600

    /// A photo for `images`, as the base64 the API takes: JPEG, PNG, WebP or
    /// GIF, 10 MB or smaller as base64. HEIC is refused by the API, so send a JPEG or PNG.
    public static func encodeImage(_ data: Data) throws -> String {
        guard !data.isEmpty else {
            throw VedikaApiError("The photo is empty", body: ["code": "IMAGE_INPUT_INVALID"])
        }
        return data.base64EncodedString()
    }

    private func questionBody(
        _ question: String, birthDetails: [String: Any], language: String?, conversationId: String?,
        system: String?, speed: String?, images: [String], systemPrompt: String?, promptSystem: String?,
        responseFormat: String?, responseSchema: [String: Any]?, thinkingSummary: Bool?,
        vastuContext: [String: Any]?, webSearch: Bool?, memoryUserId: String?, attachments: [VedikaFile],
        show: [String], tools: [VedikaTool], toolTurnId: String?, toolResults: [VedikaToolResult],
        toolChoice: [String: Any]?, maxTokens: Int?, effort: String?, model: String?, thinking: [String: Any]?, detail: String?, stop: [String],
        container: Any?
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
        if let systemPrompt { body["systemPrompt"] = systemPrompt }
        if let promptSystem { body["promptSystem"] = promptSystem }
        if let responseFormat { body["responseFormat"] = responseFormat }
        if let responseSchema { body["responseSchema"] = responseSchema }
        if let thinkingSummary { body["thinkingSummary"] = thinkingSummary }
        if let vastuContext { body["vastuContext"] = vastuContext }
        if let webSearch { body["webSearch"] = webSearch }
        if let memoryUserId { body["memoryUserId"] = memoryUserId }
        if !attachments.isEmpty { body["attachments"] = try attachments.map { try $0.block() } }
        if !show.isEmpty { body["show"] = show }
        if !tools.isEmpty { body["tools"] = tools.map(\.json) }
        if let toolTurnId { body["toolTurnId"] = toolTurnId }
        if !toolResults.isEmpty { body["toolResults"] = toolResults.map(\.json) }
        if let toolChoice { body["toolChoice"] = toolChoice }
        if let maxTokens { body["maxTokens"] = maxTokens }
        if let effort { body["effort"] = effort }
        if let model { body["model"] = model }
        if let thinking { body["thinking"] = thinking }
        if let detail { body["detail"] = detail }
        if let container { body["container"] = container }
        if !stop.isEmpty { body["stop"] = stop }
        return body
    }

    /// Ask and wait for the whole answer. `VedikaAnswer(response:)` reads it with
    /// the same fields a streamed answer has.
    ///
    /// `images` are base64, data URIs or public https URLs. A refused photo is not
    /// charged and carries an `IMAGE_INPUT_*` code on the error.
    ///
    /// `systemPrompt` is your own instructions for the answer and `promptSystem`
    /// another way to choose the chart system: `vedic`, `western`, `kp` or `vastu`. `responseSchema` is the JSON Schema of the
    /// answer, with `responseFormat: "json_schema"`. `vastuContext` is a Vastu
    /// report the question is about. `thinkingSummary` asks for a short note on
    /// how the model reasoned, which only `streamQuestion` gives.
    ///
    /// A question can also carry `attachments` (files to read with the
    /// question), `show` (what your app can show beside the answer: `chart`, `art`,
    /// `card`, `questions`), `memoryUserId` (your own id for the end user; see `getMemory`),
    /// `tools` (your own tools), and `toolTurnId` with `toolResults` to
    /// send back what your tools gave. A file that cannot be sent throws
    /// `VedikaApiError` before anything is sent.
    ///
    /// `toolChoice` is the model API's own object, such as `["type": "auto"]`.
    /// `maxTokens`, `effort` (`low`, `medium`, `high`, `xhigh` or `max`; `medium`
    /// when left out), `detail` (`brief`, `standard` or `detailed`) and `stop` shape
    /// the answer.
    /// `model` is `pro-ultra`, the same as leaving it out, or `pro-ultra-max`, the
    /// stronger model, which costs more. `thinking` with `["type": "disabled"]` has
    /// Pro Ultra answer without thinking first; it goes with `effort` `high` or lower,
    /// and Pro Ultra Max always thinks. Leave `speed` out: the levels it chose between
    /// are retired, and Vedika Pro Ultra answers them.
    /// `idempotencyKey` is your own key for this request: a repeat of the same key
    /// and question within 6 hours gives back the first answer, free. Without one,
    /// `ask` makes a new key for each call.
    public func ask(
        _ question: String, birthDetails: [String: Any], language: String? = nil,
        conversationId: String? = nil, system: String? = nil, speed: String? = nil, images: [String] = [],
        systemPrompt: String? = nil, promptSystem: String? = nil, responseFormat: String? = nil,
        responseSchema: [String: Any]? = nil, thinkingSummary: Bool? = nil, vastuContext: [String: Any]? = nil,
        webSearch: Bool? = nil, memoryUserId: String? = nil, attachments: [VedikaFile] = [],
        show: [String] = [], tools: [VedikaTool] = [], toolTurnId: String? = nil,
        toolResults: [VedikaToolResult] = [], toolChoice: [String: Any]? = nil, maxTokens: Int? = nil,
        effort: String? = nil, model: String? = nil, thinking: [String: Any]? = nil, detail: String? = nil, stop: [String] = [], container: Any? = nil, idempotencyKey: String? = nil
    ) async throws -> [String: Any] {
        let body = try questionBody(
            question, birthDetails: birthDetails, language: language, conversationId: conversationId,
            system: system, speed: speed, images: images, systemPrompt: systemPrompt, promptSystem: promptSystem,
            responseFormat: responseFormat, responseSchema: responseSchema, thinkingSummary: thinkingSummary,
            vastuContext: vastuContext, webSearch: webSearch, memoryUserId: memoryUserId, attachments: attachments,
            show: show, tools: tools, toolTurnId: toolTurnId, toolResults: toolResults, toolChoice: toolChoice,
            maxTokens: maxTokens, effort: effort, model: model, thinking: thinking, detail: detail, stop: stop,
            container: container)
        return try await post("/api/v1/astrology/query", body: body, idempotencyKey: idempotencyKey)
    }

    /// Ask and read the answer as named events. A streamed question is never
    /// sent a second time. The settings are those of `ask`.
    public func streamQuestion(
        _ question: String, birthDetails: [String: Any], language: String? = nil,
        conversationId: String? = nil, system: String? = nil, speed: String? = nil, images: [String] = [],
        systemPrompt: String? = nil, promptSystem: String? = nil, responseFormat: String? = nil,
        responseSchema: [String: Any]? = nil, thinkingSummary: Bool? = nil, vastuContext: [String: Any]? = nil,
        webSearch: Bool? = nil, memoryUserId: String? = nil, attachments: [VedikaFile] = [],
        show: [String] = [], tools: [VedikaTool] = [], toolTurnId: String? = nil,
        toolResults: [VedikaToolResult] = [], toolChoice: [String: Any]? = nil, maxTokens: Int? = nil,
        effort: String? = nil, model: String? = nil, thinking: [String: Any]? = nil, detail: String? = nil, stop: [String] = [], container: Any? = nil, idempotencyKey: String? = nil
    ) -> AsyncThrowingStream<VedikaStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body = try self.questionBody(
                        question, birthDetails: birthDetails, language: language, conversationId: conversationId,
                        system: system, speed: speed, images: images, systemPrompt: systemPrompt,
                        promptSystem: promptSystem, responseFormat: responseFormat, responseSchema: responseSchema,
                        thinkingSummary: thinkingSummary, vastuContext: vastuContext, webSearch: webSearch,
                        memoryUserId: memoryUserId, attachments: attachments, show: show, tools: tools,
                        toolTurnId: toolTurnId, toolResults: toolResults, toolChoice: toolChoice,
                        maxTokens: maxTokens, effort: effort, model: model, thinking: thinking, detail: detail, stop: stop,
                        container: container)
                    try await self.readEvents(
                        "/api/v1/astrology/query/stream", body: body, idempotencyKey: idempotencyKey
                    ) {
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
    /// words, sent as the next turn of `conversationId`. Pass the settings the
    /// first question had.
    public func replyToAskUser(
        _ picks: [String], conversationId: String, birthDetails: [String: Any],
        language: String? = nil, system: String? = nil, speed: String? = nil,
        systemPrompt: String? = nil, promptSystem: String? = nil, responseFormat: String? = nil,
        responseSchema: [String: Any]? = nil, thinkingSummary: Bool? = nil, vastuContext: [String: Any]? = nil,
        webSearch: Bool? = nil, memoryUserId: String? = nil, show: [String] = [], tools: [VedikaTool] = [],
        toolChoice: [String: Any]? = nil, maxTokens: Int? = nil, effort: String? = nil, model: String? = nil, thinking: [String: Any]? = nil, detail: String? = nil,
        stop: [String] = [], container: Any? = nil, idempotencyKey: String? = nil
    ) -> AsyncThrowingStream<VedikaStreamEvent, Error> {
        let text = picks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        if text.isEmpty {
            return AsyncThrowingStream { $0.finish(throwing: VedikaApiError("Pick at least one option label")) }
        }
        return streamQuestion(
            text, birthDetails: birthDetails, language: language,
            conversationId: conversationId, system: system, speed: speed,
            systemPrompt: systemPrompt, promptSystem: promptSystem, responseFormat: responseFormat,
            responseSchema: responseSchema, thinkingSummary: thinkingSummary, vastuContext: vastuContext,
            webSearch: webSearch, memoryUserId: memoryUserId, show: show, tools: tools,
            toolChoice: toolChoice, maxTokens: maxTokens, effort: effort, model: model, thinking: thinking, detail: detail, stop: stop,
            container: container, idempotencyKey: idempotencyKey)
    }

    private func readEvents(
        _ path: String, body: [String: Any], idempotencyKey: String?, emit: (VedikaStreamEvent) -> Void
    ) async throws {
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers(idempotencyKey: idempotencyKey, path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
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
