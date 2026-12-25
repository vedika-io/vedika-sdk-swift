import Foundation

/// The chats the API keeps. Ask with a `conversationId` to go on with one. All of these calls are free.
extension VedikaClient {
    /// The chats that are still open, the latest first, in `data.conversations`. Without a
    /// `limit` the API gives 10; the most is 100. For the next page pass `data.nextCursor`
    /// unchanged, also after an empty page; stop when it is null.
    public func getConversations(limit: Int? = nil, cursor: String? = nil) async throws -> [String: Any] {
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        guard !query.isEmpty else { return try await get("/api/v1/conversations") }
        var parts = URLComponents()
        parts.queryItems = query
        // A plus sign in a query is read as a space.
        let text = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return try await get("/api/v1/conversations?" + text)
    }

    /// One chat with its messages, in `data`. `hasSummarizedContext` says that older messages were
    /// made into a summary, so `messages` is not all of them.
    public func getConversation(_ conversationId: String) async throws -> [String: Any] {
        try await get(conversationPath(conversationId))
    }

    /// Keeps a chat for that many hours more, from 1 to 8760. A chat that has already expired is
    /// not opened again: the error's `code` is `CONVERSATION_EXPIRED`.
    @discardableResult
    public func extendConversation(_ conversationId: String, hours: Int = 24) async throws -> [String: Any] {
        try await send("POST", conversationPath(conversationId) + "/extend", body: ["hours": hours])
    }

    /// Makes the older messages of a long chat into a summary now. The API does it by itself when a
    /// chat needs it. `reason` is `compacted`, `nothing_to_compact`, `not_available` or `failed`.
    @discardableResult
    public func compactConversation(_ conversationId: String) async throws -> [String: Any] {
        try await send("POST", conversationPath(conversationId) + "/compact")
    }

    /// The id as one escaped part of the path.
    private func conversationPath(_ id: String) throws -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id != ".", id != "..",
            let segment = id.addingPercentEncoding(withAllowedCharacters: plain)
        else { throw VedikaApiError("The id is empty or not an id") }
        return "/api/v1/conversations/" + segment
    }
}
