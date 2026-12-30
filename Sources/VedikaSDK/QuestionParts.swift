// What a question can carry beside its words, what an answer can, and the calls
// for what is saved for one of your end users.
import Foundation

/// A file to read with a question, such as an old reading.
public struct VedikaFile: Equatable, Sendable {
    /// Its name, such as `reading-2024.pdf`.
    public let title: String?
    /// `application/pdf`, `text/plain`, `text/csv`, `text/markdown` or `application/json`.
    public let mediaType: String
    /// What the file holds. A text file is UTF-8. Empty for a link.
    public let data: Data
    /// The `https` link of a PDF sent by link.
    public let url: String?

    public init(mediaType: String, data: Data, title: String? = nil) {
        self.title = title
        self.mediaType = mediaType
        self.data = data
        self.url = nil
    }

    /// A PDF by its `https` link.
    public init(url: String, title: String? = nil) {
        self.title = title
        self.mediaType = "application/pdf"
        self.data = Data()
        self.url = url
    }

    private static func refused(_ message: String) -> VedikaApiError {
        VedikaApiError(message, body: ["code": "ATTACHMENT_INPUT_INVALID"])
    }

    /// The file as the API takes it: a PDF as base64 or as its link, a text file
    /// as its text. Throws `VedikaApiError` for a file that cannot be sent.
    func block() throws -> [String: Any] {
        if let url { return document(["type": "url", "url": url]) }
        guard !mediaType.isEmpty else {
            throw Self.refused("A file needs its media type, such as application/pdf")
        }
        guard !data.isEmpty else { throw Self.refused("The file is empty") }
        let pdf = mediaType == "application/pdf"
        let text: String? = pdf ? data.base64EncodedString() : String(data: data, encoding: .utf8)
        guard let content = text else {
            throw Self.refused("A text file must be UTF-8")
        }
        return document(["type": pdf ? "base64" : "text", "media_type": mediaType, "data": content])
    }

    private func document(_ source: [String: String]) -> [String: Any] {
        var block: [String: Any] = ["type": "document", "source": source]
        if let title, !title.isEmpty { block["title"] = title }
        return block
    }
}

/// One of your own tools. The model calls it when the answer needs it: see
/// `VedikaAnswer.toolCalls`.
public struct VedikaTool {
    public let name: String
    public let description: String
    /// Any JSON Schema the model API takes.
    public let inputSchema: [String: Any]
    /// Set for a tool type of the model API, such as one that starts with `bash_`.
    public let type: String?
    /// Other keys the model API takes, such as `strict` or `cache_control`.
    public let extra: [String: Any]

    public init(name: String, description: String, inputSchema: [String: Any], extra: [String: Any] = [:]) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.type = nil
        self.extra = extra
    }

    /// One of the model API's own tool types that your app runs: its type starts
    /// with `bash_`, `text_editor_`, `computer_`, `browser_`, `memory_` or `wait_`.
    /// A toolset such as `computer_toolset_20260801` takes no name. Such a tool takes no
    /// description or schema; `extra` holds its own keys, such as
    /// `display_width_px`.
    public init(type: String, name: String = "", extra: [String: Any] = [:]) {
        self.name = name
        self.description = ""
        self.inputSchema = [:]
        self.type = type
        self.extra = extra
    }

    var json: [String: Any] {
        var own: [String: Any] = name.isEmpty ? [:] : ["name": name]
        if let type {
            own["type"] = type
        } else {
            own["description"] = description
            own["inputSchema"] = inputSchema
        }
        return own.merging(extra) { _, new in new }
    }
}

/// What one of your tools gave.
public struct VedikaToolResult {
    /// The `VedikaToolCall.id`.
    public let toolUseId: String
    /// Text or any JSON value.
    public let content: Any
    public let isError: Bool

    public init(toolUseId: String, content: Any, isError: Bool = false) {
        self.toolUseId = toolUseId
        self.content = content
        self.isError = isError
    }

    var json: [String: Any] {
        var result: [String: Any] = ["toolUseId": toolUseId, "content": content]
        if isError { result["isError"] = true }
        return result
    }
}

/// One call of a tool. `input` matches the tool's schema.
public struct VedikaToolCall {
    public let id: String
    public let name: String
    public let input: [String: Any]
    /// The toolset the call belongs to, such as `computer`; nil for every other tool.
    public let toolsetName: String?
}

/// A turn that waits for your tools. Run each call, then send the same question
/// again with `turnId` as `toolTurnId` and one `VedikaToolResult` for each
/// call. A turn waits 24 hours, 7 days with an Enterprise key.
public struct VedikaToolCalls {
    public let turnId: String
    public let calls: [VedikaToolCall]

    /// Reads the `toolTurnId` and `toolUses` of an answer or of a `tool_use`
    /// event. Nil when there is no call.
    init?(json: Any?) {
        guard let map = json as? [String: Any], let uses = map["toolUses"] as? [Any] else { return nil }
        let read = uses.compactMap { item -> VedikaToolCall? in
            guard let use = item as? [String: Any], let id = use["id"] as? String, let name = use["name"] as? String
            else { return nil }
            return VedikaToolCall(
                id: id, name: name, input: use["input"] as? [String: Any] ?? [:],
                toolsetName: use["toolsetName"] as? String)
        }
        guard !read.isEmpty else { return nil }
        turnId = map["toolTurnId"] as? String ?? ""
        calls = read
    }
}

/// A picture the turn drew: a birth, transit or dasha chart, or a planet or a sign.
public struct VedikaChart: Equatable, Sendable {
    /// `natal`, `transit`, `dasha` or `art`.
    public let type: String
    public let title: String
    /// The picture in words.
    public let alt: String
    public let mimeType: String
    public let dataUrl: String

    init?(json: Any?) {
        guard let map = json as? [String: Any], let dataUrl = map["dataUrl"] as? String else { return nil }
        type = map["type"] as? String ?? ""
        title = map["title"] as? String ?? ""
        alt = map["alt"] as? String ?? ""
        mimeType = map["mimeType"] as? String ?? ""
        self.dataUrl = dataUrl
    }
}

/// The result of one calculation, to draw beside the answer.
public struct VedikaCard {
    public let tool: String
    /// The calculation's own JSON.
    public let data: Any

    init?(json: Any?) {
        guard let map = json as? [String: Any], let tool = map["tool"] as? String else { return nil }
        self.tool = tool
        data = map["data"] ?? NSNull()
    }
}

/// A finished file the model wrote with code: a CSV, or a Word, Excel,
/// PowerPoint or PDF file when `container` names that skill. Get its bytes with
/// `downloadFile(file.id)`. It is stored until you delete it.
public struct VedikaAnswerFile {
    /// Always `file`.
    public let format: String
    /// For `downloadFile`.
    public let id: String
    /// The file's name.
    public let title: String
    public let mimeType: String?
    public let sizeBytes: Int?

    init?(json: Any?) {
        guard let map = json as? [String: Any], let id = map["id"] as? String else { return nil }
        format = map["format"] as? String ?? "file"
        self.id = id
        title = map["title"] as? String ?? ""
        mimeType = map["mimeType"] as? String
        sizeBytes = (map["sizeBytes"] as? NSNumber)?.intValue
    }
}

/// A page the answer used or a search returned.
public struct VedikaWebSource: Equatable, Sendable {
    public let url: String
    public let title: String
    /// When the page was last updated, when the search knows.
    public var pageAge: String?

    static func list(_ json: Any?) -> [VedikaWebSource] {
        (json as? [Any] ?? []).compactMap { item in
            guard let page = item as? [String: Any], let url = page["url"] as? String else { return nil }
            return VedikaWebSource(url: url, title: page["title"] as? String ?? "", pageAge: page["pageAge"] as? String)
        }
    }
}

/// What a web search found and cost. Show the sources with the answer.
public struct VedikaWebSearch: Equatable, Sendable {
    public let searches: Int
    public let pagesRead: Int
    public let priceUsd: Double
    public let sources: [VedikaWebSource]
    /// Every page the searches returned, whether or not the answer used it.
    public let results: [VedikaWebSource]

    init?(json: Any?) {
        guard let map = json as? [String: Any] else { return nil }
        searches = (map["searches"] as? NSNumber)?.intValue ?? 0
        pagesRead = (map["pagesRead"] as? NSNumber)?.intValue ?? 0
        priceUsd = (map["priceUsd"] as? NSNumber)?.doubleValue ?? 0
        sources = VedikaWebSource.list(map["sources"])
        results = VedikaWebSource.list(map["results"])
    }
}

extension AskUser {
    /// The `askUser` of a whole answer, the same shape as the `ask_user` event.
    init?(json: Any?) {
        guard let map = json as? [String: Any], let bytes = try? JSONSerialization.data(withJSONObject: map),
            let ask = try? JSONDecoder().decode(AskUser.self, from: bytes)
        else { return nil }
        self = ask
    }
}

extension VedikaClient {
    /// What is saved for one of your end users, by the `memoryUserId` you send with
    /// their questions: `memoryUserId`, `text` and `updatedAt`. When nothing is
    /// saved, the error's `code` is `MEMORY_NOT_FOUND`. It is free.
    public func getMemory(_ memoryUserId: String) async throws -> [String: Any] {
        try await get("/api/v1/memory/" + pathSegment(memoryUserId))
    }

    /// Replaces what is saved for one of your end users. Memory across chats must be
    /// on for the key (dashboard, AI defaults). It is free.
    public func replaceMemory(_ memoryUserId: String, text: String) async throws -> [String: Any] {
        try await send("PUT", "/api/v1/memory/" + pathSegment(memoryUserId), body: ["text": text])
    }

    /// Deletes what is saved for one of your end users. `deleted` says whether
    /// there was anything. It is free, and works with memory off too.
    @discardableResult
    public func deleteMemory(_ memoryUserId: String) async throws -> [String: Any] {
        try await send("DELETE", "/api/v1/memory/" + pathSegment(memoryUserId))
    }

    /// Deletes one conversation.
    @discardableResult
    public func deleteConversation(_ conversationId: String) async throws -> [String: Any] {
        try await send("DELETE", "/api/v1/conversations/" + pathSegment(conversationId))
    }

    /// `id` as one escaped path segment.
    func pathSegment(_ id: String) throws -> String {
        let plain = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id != ".", id != "..",
            let segment = id.addingPercentEncoding(withAllowedCharacters: plain)
        else { throw VedikaApiError("The id is empty or not an id") }
        return segment
    }
}
