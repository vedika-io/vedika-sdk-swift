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

    func testPrintingTheTextOfEveryEventPrintsTheAnswer() async throws {
        func frame(_ name: String, _ data: [String: Any]) throws -> String {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
            return "event: \(name)\ndata: \(json)\n\n"
        }
        for (first, second, third) in [
            ("Your Moon is in Aquarius.", "It sits in your 6th house.", "Keep evenings for rest."),
            ("Aapka Moon Kumbh mein hai.", "Yeh 6th house mein baitha hai.", "Shaam ko aaram kijiye, btaiye kb free hain?"),
            ("आपका चंद्रमा कुंभ में है।", "यह छठे भाव में है।", "शाम को आराम कीजिए।"),
        ] {
            let answer = "\(first) \(second)\n\n\(third)"
            let pieces = try frame("clause", ["text": first]) + frame("clause", ["text": second])
                + frame("clause", ["text": third, "gap": "\n\n"])
            let done = try frame("completed", ["success": true, "response": answer])
            // In pieces, and whole: a short answer has no clause event.
            for body in [pieces + done, done] {
                server.enqueue(.init(headers: ["Content-Type": "text/event-stream"], body: body))
                var printed = ""
                for try await event in try client().streamQuestion("q", birthDetails: birth) { printed += event.text ?? "" }
                XCTAssertEqual(printed, answer)
            }
            server.enqueue(.init(body: pieces))
            do {
                _ = try await client().streamQuestion("q", birthDetails: birth).finalAnswer()
                XCTFail("a cut stream must throw")
            } catch let error as VedikaStreamCutError {
                XCTAssertEqual(error.partialAnswer, answer)
            }
        }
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
            _ = try await client().ask("q", birthDetails: birth, images: Array(repeating: "aaaa", count: 601))  // test-change-ok: the limit moved to the model API's own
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

    // English, Hinglish with dropped vowels, Hindi and Tamil.
    private let questions = [
        "What did this reading say about my career?",
        "is reading me career ka kya likha h, btaiye",
        "इस रीडिंग में करियर के बारे में क्या लिखा है?",
        "இந்த வாசிப்பில் தொழில் பற்றி என்ன எழுதியுள்ளது?",
    ]

    private func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func sse(_ name: String, _ data: String) -> String { "event: \(name)\ndata: \(data)\n\n" }

    /// The parts an answer can carry beside `words`.
    private func besideParts(_ words: String) -> [String: [String: Any]] {
        let call: [String: Any] = ["id": "call_1", "name": "saved_dates", "input": ["year": 2027]]
        let source = ["url": "https://example.com/tithi", "title": words]
        let option: [String: Any] = ["label": words, "recommended": true]
        let question: [String: Any] = [
            "id": "q1", "header": "Focus", "question": words, "multi_select": false, "options": [option],
        ]
        let click: [String: Any] = ["id": "call_2", "name": "left_click", "toolsetName": "computer", "input": [String: Any]()]
        return [
            "toolUse": ["stopReason": "tool_use", "toolTurnId": "turn_1", "toolUses": [call, click]],
            "chart": [
                "type": "natal", "title": words, "alt": "Saturn in house 10", "mimeType": "image/svg+xml",
                "dataUrl": "data:image/svg+xml;base64,PHN2Zy8+",
            ],
            "card": ["tool": "vedika_dasha", "data": ["current": words]],
            "file": ["format": "file", "id": "file_1", "title": words, "mimeType": "text/csv", "sizeBytes": 12],
            "web": ["searches": 2, "pagesRead": 1, "priceUsd": 0.04, "sources": [source]],
            "ask": ["call_id": "call_2", "questions": [question]],
        ]
    }

    private func checkParts(_ answer: VedikaAnswer, _ words: String, limited: String) {
        XCTAssertEqual(answer.answer, words)
        XCTAssertEqual(answer.toolCalls?.turnId, "turn_1")
        XCTAssertEqual(answer.toolCalls?.calls.map(\.id), ["call_1", "call_2"])
        XCTAssertEqual(answer.toolCalls?.calls.map(\.name), ["saved_dates", "left_click"])
        XCTAssertEqual(answer.toolCalls?.calls.map(\.toolsetName), [nil, "computer"])
        XCTAssertEqual(answer.toolCalls?.calls.first?.input["year"] as? Int, 2027)
        XCTAssertEqual(answer.charts.map(\.type), ["natal"])
        XCTAssertEqual(answer.charts.map(\.title), [words])
        XCTAssertEqual(answer.charts.map(\.alt), ["Saturn in house 10"])
        XCTAssertEqual(answer.charts.map(\.mimeType), ["image/svg+xml"])
        XCTAssertEqual(answer.charts.map(\.dataUrl), ["data:image/svg+xml;base64,PHN2Zy8+"])
        XCTAssertEqual(answer.cards.map(\.tool), ["vedika_dasha"])
        XCTAssertEqual((answer.cards.first?.data as? [String: Any])?["current"] as? String, words)
        XCTAssertEqual(answer.files.map(\.format), ["file"])
        XCTAssertEqual(answer.files.map(\.id), ["file_1"])
        XCTAssertEqual(answer.files.map(\.title), [words])
        XCTAssertEqual(answer.files.first?.mimeType, "text/csv")
        XCTAssertEqual(answer.files.first?.sizeBytes, 12)
        XCTAssertEqual(answer.webSearch?.searches, 2)
        XCTAssertEqual(answer.webSearch?.pagesRead, 1)
        XCTAssertEqual(answer.webSearch?.priceUsd ?? 0, 0.04, accuracy: 1e-9)
        XCTAssertEqual(answer.webSearch?.sources, [VedikaWebSource(url: "https://example.com/tithi", title: words)])
        XCTAssertEqual(answer.limitedReason, limited)
        XCTAssertEqual(answer.askUser?.questions.map(\.question), [words])
    }

    func testEverySettingGoesOnTheWireUnderItsAPIName() async throws {
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "properties": [String: Any]()]
        let about = "The dates this person saved in the app."
        for (index, question) in questions.enumerated() {
            server.enqueue(.init())
            _ = try await client().ask(
                question, birthDetails: birth, speed: "pro-ultra", systemPrompt: question, promptSystem: "kp",
                responseFormat: "json_schema", responseSchema: schema, thinkingSummary: true,
                vastuContext: ["facing": "north"], webSearch: false, memoryUserId: "user:42@app",
                attachments: [
                    VedikaFile(mediaType: "application/pdf", data: Data("%PDF-1.7".utf8), title: "reading-2024.pdf"),
                    VedikaFile(mediaType: "text/plain", data: Data(question.utf8)),
                ],
                show: ["chart", "card", "file"],
                tools: [VedikaTool(name: "saved_dates", description: about, inputSchema: schema)],
                toolTurnId: "turn_1",
                toolResults: [
                    VedikaToolResult(toolUseId: "call_1", content: ["dates": ["2027-02-14"]]),
                    VedikaToolResult(toolUseId: "call_2", content: question, isError: true),
                ])
            let files: [[String: Any]] = [
                [
                    "type": "document", "title": "reading-2024.pdf",
                    "source": ["type": "base64", "media_type": "application/pdf", "data": "JVBERi0xLjc="],
                ],
                ["type": "document", "source": ["type": "text", "media_type": "text/plain", "data": question]],
            ]
            let tools: [[String: Any]] = [["name": "saved_dates", "description": about, "inputSchema": schema]]
            let results: [[String: Any]] = [
                ["toolUseId": "call_1", "content": ["dates": ["2027-02-14"]]],
                ["toolUseId": "call_2", "content": question, "isError": true],
            ]
            let expected: [String: Any] = [
                "question": question, "birthDetails": birth, "speed": "pro-ultra", "systemPrompt": question,
                "promptSystem": "kp", "responseFormat": "json_schema", "responseSchema": schema,
                "thinkingSummary": true, "vastuContext": ["facing": "north"], "webSearch": false,
                "memoryUserId": "user:42@app", "attachments": files, "show": ["chart", "card", "file"], "tools": tools,
                "toolTurnId": "turn_1", "toolResults": results,
            ]
            XCTAssertEqual(try sent(index) as NSDictionary, expected as NSDictionary)
        }
    }

    func testTypedToolToolChoiceALinkedPDFAndTheCallersKeyGoOnAskAndStream() async throws {
        let link = "https://example.com/reading.pdf"
        let header = { (index: Int, name: String) -> String? in
            self.server.requests()[index].headers.first { $0.key.lowercased() == name }?.value
        }
        for (index, question) in questions.enumerated() {
            let tools = [
                VedikaTool(type: "computer_20250124", name: "computer", extra: ["display_width_px": 1024]),
                VedikaTool(name: "saved_dates", description: "Saved dates.", inputSchema: [:], extra: ["strict": true]),
                VedikaTool(type: "computer_toolset_20260801"),
            ]
            let results = [VedikaToolResult(toolUseId: "call_1", content: [["type": "text", "text": question]])]
            server.enqueue(.init())
            _ = try await client().ask(
                question, birthDetails: birth, speed: "pro-ultra", attachments: [VedikaFile(url: link, title: "r.pdf")],
                tools: tools, toolTurnId: "turn_1", toolResults: results, toolChoice: ["type": "any"], maxTokens: 900,
                effort: "high", model: "pro-ultra", thinking: ["type": "disabled"], detail: "brief", stop: ["END"], idempotencyKey: "order-0000000000000001")
            server.enqueue(.init(body: "event: completed\ndata: {\"response\":\"ok\"}\n\n"))
            _ = try await client().streamQuestion(
                question, birthDetails: birth, speed: "pro-ultra", attachments: [VedikaFile(url: link, title: "r.pdf")],
                tools: tools, toolTurnId: "turn_1", toolResults: results, toolChoice: ["type": "any"], maxTokens: 900,
                effort: "high", model: "pro-ultra", thinking: ["type": "disabled"], detail: "brief", stop: ["END"], idempotencyKey: "order-0000000000000002"
            ).finalAnswer()
            let file: [String: Any] = ["type": "document", "title": "r.pdf", "source": ["type": "url", "url": link]]
            let typed: [String: Any] = ["type": "computer_20250124", "name": "computer", "display_width_px": 1024]
            let own: [String: Any] = [
                "name": "saved_dates", "description": "Saved dates.", "inputSchema": [String: Any](), "strict": true,
            ]
            let blocks: [[String: Any]] = [["type": "text", "text": question]]
            let result: [String: Any] = ["toolUseId": "call_1", "content": blocks]
            let expected: [String: Any] = [
                "question": question, "birthDetails": birth, "speed": "pro-ultra", "attachments": [file],
                "tools": [typed, own, ["type": "computer_toolset_20260801"]], "toolTurnId": "turn_1", "toolResults": [result],
                "toolChoice": ["type": "any"], "maxTokens": 900, "effort": "high", "model": "pro-ultra", "thinking": ["type": "disabled"], "detail": "brief", "stop": ["END"],
            ]
            XCTAssertEqual(try sent(index * 2) as NSDictionary, expected as NSDictionary)
            XCTAssertEqual(try sent(index * 2 + 1) as NSDictionary, expected as NSDictionary)
            XCTAssertEqual(header(index * 2, "idempotency-key"), "order-0000000000000001")
            XCTAssertEqual(header(index * 2 + 1, "idempotency-key"), "order-0000000000000002")
        }
    }

    func testASettingThatWasNotSetIsNotSent() async throws {
        for (index, question) in questions.enumerated() {
            server.enqueue(.init())
            _ = try await client().ask(question, birthDetails: birth, attachments: [], show: [], tools: [])
            let expected: [String: Any] = ["question": question, "birthDetails": birth]
            XCTAssertEqual(try sent(index) as NSDictionary, expected as NSDictionary)
        }
    }

    func testWhatComesBesideTheWordsIsTheSameStreamedOrNot() async throws {
        for words in questions {
            let parts = besideParts(words)
            let toolUse = try XCTUnwrap(parts["toolUse"])
            let chart = try XCTUnwrap(parts["chart"])
            let card = try XCTUnwrap(parts["card"])
            let web = try XCTUnwrap(parts["web"])
            let ask = try XCTUnwrap(parts["ask"])

            var whole = toolUse
            whole["success"] = true
            whole["response"] = words
            whole["charts"] = [chart]
            whole["cards"] = [card]
            whole["files"] = [try XCTUnwrap(parts["file"])]
            whole["webSearch"] = web
            whole["answerLimited"] = ["reason": "time"]
            whole["askUser"] = ask
            server.enqueue(.init(body: try json(whole)))
            let reply = try await client().ask(words, birthDetails: birth, speed: "pro-ultra")
            let asked = VedikaAnswer(response: reply)
            checkParts(asked, words, limited: "time")
            XCTAssertNil(asked.thinkingSummary)

            var frames = sse("chart", try json(chart))
            frames += sse("card", try json(card))
            frames += sse("file", try json(try XCTUnwrap(parts["file"])))
            frames += sse("tool_use_delta", try json(["id": "call_1", "name": "saved_dates", "partialJson": ""]))
            frames += sse("web_search", try json(web))
            frames += sse("clause", try json(["text": words]))
            frames += sse("thinking_summary", try json(["text": "Lagna dekha."]))
            frames += sse("answer_limited", try json(["reason": "length"]))
            frames += sse("tool_use", try json(toolUse))
            frames += sse("ask_user", try json(ask))
            let done: [String: Any] = ["success": true, "response": words]
            frames += sse("completed", try json(done))
            server.enqueue(.init(headers: ["Content-Type": "text/event-stream"], body: frames))
            var kinds: [VedikaStreamEvent.Kind] = []
            let answer = try await client().streamQuestion(words, birthDetails: birth, thinkingSummary: true)
                .finalAnswer { kinds.append($0.kind) }
            XCTAssertEqual(
                kinds,
                [.chart, .card, .file, .toolUseDelta, .webSearch, .clause, .thinkingSummary, .answerLimited, .toolUse, .askUser, .completed])
            checkParts(answer, words, limited: "length")
            XCTAssertEqual(answer.thinkingSummary, "Lagna dekha.")
        }
    }

    func testAPartThatCannotBeReadKeepsTheWords() async throws {
        for words in questions {
            let cards: [Any] = [1, ["tool": 2]]
            let whole: [String: Any] = [
                "response": words, "toolUses": ["id": 1], "charts": "none", "cards": cards, "webSearch": "none",
                "askUser": 5, "answerLimited": [String](),
            ]
            server.enqueue(.init(body: try json(whole)))
            let asked = VedikaAnswer(response: try await client().ask(words, birthDetails: birth))

            let unreadable = [
                ("chart", "\"none\""), ("card", "7"), ("file", "7"), ("web_search", "[]"), ("tool_use", "{\"toolUses\":\"none\"}"),
                ("answer_limited", "null"), ("thinking_summary", "{\"text\":3}"),
            ]
            var frames = unreadable.map { sse($0.0, $0.1) }.joined()
            frames += sse("clause", try json(["text": words]))
            let done: [String: Any] = ["success": true, "response": words]
            frames += sse("completed", try json(done))
            server.enqueue(.init(headers: ["Content-Type": "text/event-stream"], body: frames))
            let streamed = try await client().streamQuestion(words, birthDetails: birth).finalAnswer()

            for answer in [asked, streamed] {
                XCTAssertEqual(answer.answer, words)
                XCTAssertNil(answer.toolCalls)
                XCTAssertTrue(answer.charts.isEmpty)
                XCTAssertTrue(answer.cards.isEmpty)
                XCTAssertTrue(answer.files.isEmpty)
                XCTAssertNil(answer.webSearch)
                XCTAssertNil(answer.askUser)
                XCTAssertNil(answer.limitedReason)
                XCTAssertNil(answer.thinkingSummary)
            }
        }
    }

    func testMemoryIsReadReplacedAndDeleted() async throws {
        let path = "/api/v1/memory/user%3A42%40app"
        for words in questions {
            let saved = try json(["memoryUserId": "user:42@app", "text": words, "updatedAt": "2026-12-22T10:00:00Z"])
            let start = server.requests().count
            server.enqueue(.init(body: saved))
            let read = try await client().getMemory("user:42@app")
            XCTAssertEqual(read["text"] as? String, words)
            server.enqueue(.init(body: saved))
            _ = try await client().replaceMemory("user:42@app", text: words)
            server.enqueue(.init(body: #"{"memoryUserId":"user:42@app","deleted":true}"#))
            let deleted = try await client().deleteMemory("user:42@app")
            XCTAssertEqual(deleted["deleted"] as? Bool, true)
            server.enqueue(.init())
            try await client().deleteConversation("conv/1")

            let requests = Array(server.requests().dropFirst(start))
            XCTAssertEqual(requests.map(\.method), ["GET", "PUT", "DELETE", "DELETE"])
            XCTAssertEqual(requests.map(\.path), [path, path, path, "/api/v1/conversations/conv%2F1"])
            XCTAssertEqual(try sent(start + 1)["text"] as? String, words)
        }
    }

    func testAFileOrAnIdThatCannotBeSentIsRefusedBeforeSending() async throws {
        let file = VedikaFile(mediaType: "text/plain", data: Data("1".utf8))
        let refused: [[VedikaFile]] = [
            // test-change-ok: the limit moved to the model API's own
            [VedikaFile(mediaType: "text/plain", data: Data())],
            [VedikaFile(mediaType: "", data: Data("1".utf8))],
            [VedikaFile(mediaType: "text/csv", data: Data([0xFF, 0xFE, 0x00]))],
        ]
        for files in refused {
            do {
                _ = try await client().ask("q", birthDetails: birth, attachments: files)
                XCTFail("a file that cannot be sent must throw")
            } catch is VedikaApiError {}
            do {
                _ = try await client().streamQuestion("q", birthDetails: birth, attachments: files).finalAnswer()
                XCTFail("a file that cannot be sent must throw")
            } catch let error as VedikaApiError {
                XCTAssertNil(error.statusCode)
            }
        }
        for id in ["", " ", ".", ".."] {
            do {
                _ = try await client().getMemory(id)
                XCTFail("not an id")
            } catch is VedikaApiError {}
            do {
                _ = try await client().replaceMemory(id, text: "x")
                XCTFail("not an id")
            } catch is VedikaApiError {}
            do {
                try await client().deleteMemory(id)
                XCTFail("not an id")
            } catch is VedikaApiError {}
            do {
                try await client().deleteConversation(id)
                XCTFail("not an id")
            } catch is VedikaApiError {}
        }
        XCTAssertTrue(server.requests().isEmpty)
    }
}
