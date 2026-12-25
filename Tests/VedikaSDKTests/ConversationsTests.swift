import Foundation
import XCTest

@testable import VedikaSDK

/// Listing, reading, keeping and compacting a saved chat, against a real loopback socket.
final class ConversationsTests: XCTestCase {
    private var server: LoopbackHTTPServer!

    override func setUpWithError() throws {
        server = LoopbackHTTPServer()
        try server.start()
    }

    override func tearDown() {
        server.stop()
        server = nil
    }

    private func client() throws -> VedikaClient { try VedikaClient(apiKey: "vk_test_x", baseURL: server.baseURL) }

    private func reply(_ body: String) {
        var response = LoopbackHTTPServer.StubResponse()
        response.body = body
        server.enqueue(response)
    }

    func testAChatIsReadWithItsMessages() async throws {
        let words = ["When should I marry?", "shadi kb hogi btaiye", "मेरी शादी कब होगी?", "உங்கள் திருமணம்"]
        let rows = words.map { #"{"role":"user","content":"\#($0)"}"# }.joined(separator: ",")
        reply(#"{"success":true,"data":{"conversationId":"conv_1","messages":[\#(rows)]}}"#)
        let chat = try await client().getConversation("conv_1")
        let messages = (chat["data"] as? [String: Any])?["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.compactMap { $0["content"] as? String }, words)
        XCTAssertEqual(server.requests().first?.path, "/api/v1/conversations/conv_1")
    }

    func testChatsAreListedPageByPage() async throws {
        reply(#"{"success":true,"data":{"conversations":[],"nextCursor":null}}"#)
        reply(#"{"success":true,"data":{"conversations":[],"nextCursor":null}}"#)
        _ = try await client().getConversations()
        _ = try await client().getConversations(limit: 50, cursor: "c1+2")
        XCTAssertEqual(
            server.requests().map(\.path), ["/api/v1/conversations", "/api/v1/conversations?limit=50&cursor=c1%2B2"])
    }

    func testAChatIsKeptAndCompacted() async throws {
        reply(#"{"success":true,"conversationId":"conv_1"}"#)
        reply(#"{"conversationId":"conv_1","compacted":true,"reason":"compacted","tokensBefore":9000,"tokensAfter":600}"#)
        try await client().extendConversation("conv_1", hours: 720)
        let done = try await client().compactConversation("conv_1")
        XCTAssertEqual(done["reason"] as? String, "compacted")
        let seen = server.requests()
        XCTAssertEqual(
            seen.map { $0.method + " " + $0.path },
            ["POST /api/v1/conversations/conv_1/extend", "POST /api/v1/conversations/conv_1/compact"])
        let sent = try JSONSerialization.jsonObject(with: seen[0].body) as? [String: Int]
        XCTAssertEqual(sent, ["hours": 720])
    }
}
