import Foundation
import XCTest

@testable import VedikaSDK

/// Error classification and idempotency-key policy, against a real loopback
/// socket. Mirrors `sdks/android/.../ErrorHandlingTest.kt`.
final class ErrorHandlingTests: XCTestCase {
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

    private func header(_ wire: LoopbackHTTPServer.RecordedRequest, _ name: String) -> String? {
        wire.headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }

    private func stub(_ status: Int, _ body: String, headers: [String: String] = [:]) -> LoopbackHTTPServer.StubResponse {
        var response = LoopbackHTTPServer.StubResponse(status: status, reason: "Stub", body: body)
        for (key, value) in headers { response.headers[key] = value }
        return response
    }

    func testInsufficientBalanceIsTypedAndNeverRetried() async throws {
        server.enqueue(stub(402, #"{"success":false,"error":"Insufficient balance","code":"INSUFFICIENT_BALANCE","wallet":{"required":0.5,"available":0.12,"deficit":0.38},"purchaseUrl":"https://vedika.io/dashboard/billing"}"#))
        server.enqueue(stub(200, #"{"success":true}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 402 must throw")
        } catch let error as VedikaInsufficientCredits {
            XCTAssertEqual(error.code, "INSUFFICIENT_BALANCE")
            XCTAssertEqual(error.required, 0.5)
            XCTAssertEqual(error.available, 0.12)
            XCTAssertEqual(error.deficit, 0.38)
            XCTAssertEqual(error.purchaseUrl, "https://vedika.io/dashboard/billing")
        }
        XCTAssertEqual(server.requests().count, 1)
    }

    func testInsufficientBalanceToleratesAMissingWalletBlock() async throws {
        server.enqueue(stub(402, #"{"error":"no funds"}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 402 must throw")
        } catch let error as VedikaInsufficientCredits {
            XCTAssertNil(error.required)
            XCTAssertNil(error.deficit)
        }
    }

    func testDailyLimitIsNotRetryableAndIgnoresRateLimitHeaders() async throws {
        server.enqueue(stub(
            429, #"{"success":false,"code":"DAILY_LIMIT_EXCEEDED","message":"Daily limit reached","retryAfter":3600,"upgradeUrl":"https://vedika.io/pricing"}"#,
            headers: ["x-ratelimit-remaining": "59", "Retry-After": "1"]))
        server.enqueue(stub(200, #"{"success":true}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 429 must throw")
        } catch let error as VedikaRateLimitError {
            XCTAssertTrue(error.isDailyLimit)
            XCTAssertFalse(error.isRetryable)
            XCTAssertEqual(error.upgradeUrl, "https://vedika.io/pricing")
        }
        XCTAssertEqual(server.requests().count, 1)
    }

    func testMonthlySpendLimitIsNotRetryableAndIsNotADailyLimit() async throws {
        server.enqueue(stub(
            429, #"{"success":false,"code":"MONTHLY_SPEND_LIMIT_REACHED","message":"Monthly spend limit reached","retryAfter":1}"#,
            headers: ["x-ratelimit-remaining": "59", "Retry-After": "1"]))
        server.enqueue(stub(200, #"{"success":true}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 429 must throw")
        } catch let error as VedikaRateLimitError {
            XCTAssertEqual(error.code, "MONTHLY_SPEND_LIMIT_REACHED")
            XCTAssertTrue(error.isMonthlySpendLimit)
            XCTAssertFalse(error.isDailyLimit)
            XCTAssertFalse(error.isRetryable)
        }
        XCTAssertEqual(server.requests().count, 1)
    }

    func testPerMinuteLimitCarriesRetryAfterFromTheBodyBeforeTheHeader() async throws {
        server.enqueue(stub(429, #"{"code":"RATE_LIMIT_EXCEEDED","retryAfter":7}"#, headers: ["Retry-After": "99"]))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 429 must throw")
        } catch let error as VedikaRateLimitError {
            XCTAssertTrue(error.isRetryable)
            XCTAssertEqual(error.retryAfterSeconds, 7)
        }
        server.enqueue(stub(429, #"{"code":"RATE_LIMITED"}"#, headers: ["Retry-After": "12"]))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 429 must throw")
        } catch let error as VedikaRateLimitError {
            XCTAssertEqual(error.retryAfterSeconds, 12)
        }
    }

    func testUnauthorizedIsNotRetried() async throws {
        server.enqueue(stub(401, #"{"error":"Invalid API key"}"#, headers: ["WWW-Authenticate": #"Bearer error="invalid_token""#]))
        server.enqueue(stub(200, #"{"success":true}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 401 must throw")
        } catch is VedikaAuthError {}
        XCTAssertEqual(server.requests().count, 1)
    }

    func testEvery2xxIsSuccess() async throws {
        for status in [201, 202] {
            server.enqueue(stub(status, #"{"success":true,"data":{"jobId":"x"}}"#))
            let body = try await client().get("/v2/astrology/vastu/jobs/vjob_0123456789abcdef0123456789abcdef")
            XCTAssertEqual(body["success"] as? Bool, true, "\(status)")
        }
    }

    func testAPaidGetResentAfterA503CarriesTheSameKey() async throws {
        server.enqueue(stub(503, #"{"error":"down"}"#))
        server.enqueue(stub(200, #"{"success":true}"#))
        _ = try await client().get("/v2/astrology/panchang")
        let wires = server.requests()
        XCTAssertEqual(wires.count, 2)
        let first = header(wires[0], "Idempotency-Key")
        XCTAssertFalse((first ?? "").isEmpty)
        XCTAssertEqual(header(wires[1], "Idempotency-Key"), first)
    }

    func testAKeyNamedInTheBodyIsRepeatedInTheHeader() async throws {
        server.enqueue(stub(200, #"{"success":true}"#))
        _ = try await client().post("/v2/reports/prebuilt/generate", body: ["idempotencyKey": "order-123"])
        let wire = try XCTUnwrap(server.requests().first)
        XCTAssertEqual(header(wire, "Idempotency-Key"), "order-123")
    }

    func testIdempotencyErrorsStayPlain422sAndAreNotResent() async throws {
        server.enqueue(stub(422, #"{"code":"IDEMPOTENCY_KEY_REUSED","error":"reused"}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 422 must throw")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.code, "IDEMPOTENCY_KEY_REUSED")
        }
        XCTAssertEqual(server.requests().count, 1)
    }

    func testCallsSendOneIdempotencyKeyAndNoOtherIdentityHeader() async throws {
        server.enqueue(stub(200, #"{"success":true}"#))
        _ = try await client().post("/api/v1/astrology/query", body: ["question": "q"])
        let wire = try XCTUnwrap(server.requests().first)
        XCTAssertNotNil(header(wire, "Idempotency-Key"))
        XCTAssertNil(header(wire, "X-Idempotency-Key"))
        XCTAssertNil(header(wire, "X-Request-Id"))
        XCTAssertEqual(header(wire, "Authorization"), "Bearer vk_test_x")
    }

    func testSDKVersionHeaderMatchesTheReleaseInPackageMetadata() async throws {
        server.enqueue(stub(200, #"{"success":true}"#))
        _ = try await client().vastu.vastuScore("overall", params: [:])
        let wire = try XCTUnwrap(server.requests().first)
        XCTAssertEqual(header(wire, "X-SDK"), "vedika-swift/1.9.0")
    }

    func testNestedErrorExtractsCodeAndMessage() async throws {
        server.enqueue(stub(400, #"{"success":false,"error":{"code":"MISSING_DATETIME","message":"datetime is required"}}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 400 must throw")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.statusCode, 400)
            XCTAssertEqual(error.code, "MISSING_DATETIME")
            XCTAssertEqual(error.message, "datetime is required")
        }
    }

    func test529ModelErrorExtractsErrorTypeAndMessage() async throws {
        for _ in 0..<3 {
            server.enqueue(stub(529, #"{"type":"error","error":{"type":"overloaded_error","message":"The model is busy"}}"#))
        }
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 529 must throw")
        } catch let error as VedikaServerError {
            XCTAssertEqual(error.statusCode, 529)
            XCTAssertEqual(error.code, "overloaded_error")
            XCTAssertEqual(error.message, "The model is busy")
        }
        XCTAssertEqual(server.requests().count, 3)
    }

    func test429NestedErrorAndRetryAfterSecondsAreParsed() async throws {
        server.enqueue(stub(429, #"{"success":false,"error":{"code":"DAILY_LIMIT_EXCEEDED","message":"Daily cap reached"},"retryAfterSeconds":45}"#))
        do {
            _ = try await client().vastu.vastuScore("overall", params: [:])
            XCTFail("a 429 must throw")
        } catch let error as VedikaRateLimitError {
            XCTAssertEqual(error.code, "DAILY_LIMIT_EXCEEDED")
            XCTAssertEqual(error.message, "Daily cap reached")
            XCTAssertTrue(error.isDailyLimit)
            XCTAssertFalse(error.isRetryable)
            XCTAssertEqual(error.retryAfterSeconds, 45)
        }
        XCTAssertEqual(server.requests().count, 1)
    }
}
