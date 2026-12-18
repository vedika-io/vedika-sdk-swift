import Foundation
import XCTest

@testable import VedikaSDK

final class AnswerStreamTests: XCTestCase {
    private var server: LoopbackHTTPServer!
    private let birth: [String: Any] = ["datetime": "2000-01-01T00:00:00Z", "latitude": 0, "longitude": 0]

    override func setUpWithError() throws {
        server = LoopbackHTTPServer()
        try server.start()
    }

    override func tearDown() {
        server.stop()
        server = nil
    }

    private func client() throws -> VedikaClient { try VedikaClient(apiKey: "vk_test", baseURL: server.baseURL) }

    private func sent(_ index: Int) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: server.requests()[index].body) as? [String: Any])
    }

    private func wire() throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "ask-user-stream", withExtension: "sse"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testAskUserAndTheReplyKeepOneConversation() async throws {
        let fixture = try wire()
        for question in ["What first?", "pehle kya dekhu btaiye, smjh nhi aa rha", "पहले क्या देखूँ?"] {
            server.enqueue(.init(headers: ["Content-Type": "text/event-stream"], body: fixture))
            var kinds: [VedikaStreamEvent.Kind] = []
            let answer = try await client().streamQuestion(question, birthDetails: birth)
                .finalAnswer { kinds.append($0.kind) }
            XCTAssertEqual(
                kinds,
                [.started, .stageCompleted, .progress, .clause, .askUser, .completed, .billingCompleted, .dataSources])
            XCTAssertEqual(answer.conversationId, "conv_abc123")
            XCTAssertEqual(answer.askUser?.questions[0].options.map(\.label), ["Career", "करियर और धन", "Shaadi"])
            XCTAssertEqual(try sent(server.requests().count - 1)["question"] as? String, question)
        }
        server.enqueue(.init(body: fixture))
        _ = try await client().replyToAskUser(["करियर और धन"], conversationId: "conv_abc123", birthDetails: birth)
            .finalAnswer()
        let reply = try sent(server.requests().count - 1)
        XCTAssertEqual(reply["question"] as? String, "करियर और धन")
        XCTAssertEqual(reply["conversationId"] as? String, "conv_abc123")
    }

    func testACutStreamKeepsTheTextAndIsNotAnAnswer() async throws {
        server.enqueue(.init(body: "event: clause\ndata: {\"text\":\"Shani \"}\n\n"))
        do {
            _ = try await client().streamQuestion("q", birthDetails: birth).finalAnswer()
            XCTFail("a cut stream must throw")
        } catch let error as VedikaStreamCutError {
            XCTAssertEqual(error.partialAnswer, "Shani ")
        }
    }

    func testARefusalAndAnErrorFrameAreTyped() async throws {
        server.enqueue(.init(status: 402, reason: "Payment Required", body: #"{"error":"no balance"}"#))
        do {
            _ = try await client().streamQuestion("q", birthDetails: birth).finalAnswer()
            XCTFail("402 must throw")
        } catch is VedikaInsufficientCredits {}
        server.enqueue(.init(body: "event: error\ndata: {\"message\":\"slow down\",\"statusCode\":429}\n\n"))
        do {
            _ = try await client().streamQuestion("q", birthDetails: birth).finalAnswer()
            XCTFail("an error frame must throw")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.statusCode, 429)
        }
        XCTAssertEqual(server.requests().count, 2, "a streamed question is never sent twice")
    }

    func testImagesGoOnTheWireAndSixAreRefused() async throws {
        server.enqueue(.init())
        _ = try await client().ask("इस कुंडली की फोटो देखिए", birthDetails: birth, speed: "pro-ultra", images: ["iVBORw=="])
        XCTAssertEqual(try sent(0)["images"] as? [String], ["iVBORw=="])
        do {
            _ = try await client().ask("q", birthDetails: birth, images: Array(repeating: "aaaa", count: 6))
            XCTFail("six images must be refused")
        } catch is VedikaApiError {}
        XCTAssertEqual(server.requests().count, 1)
    }

    func testAPhotoIsEncodedForImagesAndAnEmptyOneIsRefused() async throws {
        let photo = try VedikaClient.encodeImage(Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(photo, "iVBORw==")
        server.enqueue(.init())
        _ = try await client().ask("meri kundli ki photo dekho", birthDetails: birth, speed: "pro-ultra", images: [photo])
        XCTAssertEqual(try sent(0)["images"] as? [String], ["iVBORw=="])
        do {
            _ = try VedikaClient.encodeImage(Data())
            XCTFail("an empty photo must be refused")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.code, "IMAGE_INPUT_INVALID")
        }
    }
}
