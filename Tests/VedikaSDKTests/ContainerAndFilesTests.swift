import XCTest
@testable import VedikaSDK

final class ContainerAndFilesTests: XCTestCase {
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

    private func canonical(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["container": value], options: [.sortedKeys])
    }

    func testTheContainerIsSentAsWritten() async throws {
        let skills: [String: Any] = ["skills": [["skill_id": "pdf", "version": "latest"]], "id": "cont_1"]
        let questions = ["Make my chart a PDF", "meri kundli ka pdf bna do, btaiye", "मेरी कुंडली की PDF बना दीजिए", "என் ஜாதகத்தை PDF ஆக்குங்கள்"]
        for question in questions {
            for container in [skills as Any, "cont_abc123" as Any] {
                server.enqueue(.init(body: #"{"response":"ok"}"#))
                server.enqueue(.init(headers: ["Content-Type": "text/event-stream"],
                                     body: "event: completed\ndata: {\"response\":\"ok\"}\n\n"))
                let before = server.requests().count
                _ = try await client().ask(question, birthDetails: birth, container: container)
                for try await _ in try client().streamQuestion(question, birthDetails: birth, container: container) {}
                for request in server.requests().dropFirst(before) {
                    let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
                    XCTAssertEqual(try canonical(XCTUnwrap(body["container"])), try canonical(container))
                }
            }
        }
    }

    func testAFileComesBackByteForByte() async throws {
        let file = Data([0x25, 0x50, 0x00, 0xff, 0xfe, 0x20])
        server.enqueue(.init(headers: ["Content-Type": "application/pdf"], bytes: file))
        let got = try await client().downloadFile("file_a b?")
        XCTAssertEqual(got, file)
        XCTAssertEqual(server.requests()[0].path, "/v1/files/file_a%20b%3F/content")
    }

    func testAMissingFileThrowsTheKitsError() async throws {
        server.enqueue(.init(status: 404, reason: "Not Found", body: #"{"error":"No such file"}"#))
        do {
            _ = try await client().downloadFile("missing")
            XCTFail("expected an error")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.statusCode, 404)
        }
    }
}
