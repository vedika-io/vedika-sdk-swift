import Foundation
import XCTest

@testable import VedikaSDK

/// Reading a palm photo, showing it, asking about it and saving its report, against a real loopback socket.
final class PalmistryTests: XCTestCase {
    private var server: LoopbackHTTPServer!
    private let photo = Data([0xFF, 0xD8, 0xFF, 0xE0])

    override func setUpWithError() throws {
        server = LoopbackHTTPServer()
        try server.start()
    }

    override func tearDown() {
        server.stop()
        server = nil
    }

    private func palm() throws -> PalmistryService {
        try VedikaClient(apiKey: "vk_test_x", baseURL: server.baseURL).palmistry
    }

    private func reply(_ body: String, status: Int = 200) {
        var response = LoopbackHTTPServer.StubResponse()
        response.status = status
        response.body = body
        server.enqueue(response)
    }

    private func sent(_ index: Int = 0) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: server.requests()[index].body) as? NSDictionary)
    }

    func testAPhotoIsReadAndShownInEveryLanguage() async throws {
        let words = [
            "en": "Your heart line is long.", "hinglish": "Aapki heart line lambi hai.",
            "hi": "आपकी हृदय रेखा लंबी है।", "ta": "உங்கள் இதய ரேகை நீளமானது.",
        ]
        for (language, text) in words {
            reply(
                #"{"success":true,"billing":{"charged":0.05},"data":{"readingId":"palm_1","summary":"\#(text)","retakeTips":[],"#
                    + #""overlay":{"data":"/9j/4A==","mediaType":"image/jpeg"},"display":{"direction":"ltr","blocks":["#
                    + ##"{"id":"line_heart","type":"line","title":"T","text":null,"hand":"right","lineKey":"heart","color":"#2ECC71","items":[],"##
                    + #""parts":[{"label":"L","text":"\#(text)"}]}]}}}"#)
            let reading = try await palm().read(photo, hand: .right, language: language, tracedPhoto: true)
            XCTAssertEqual(reading.readingId, "palm_1")
            XCTAssertEqual(reading.summary, text)
            XCTAssertEqual(reading.charged, 0.05)
            XCTAssertEqual(reading.tracedPhoto, photo)
            XCTAssertEqual(reading.display?.isRightToLeft, false)
            let block = try XCTUnwrap(reading.display?.blocks.first)
            XCTAssertEqual(block.parts.first?.text, text)
            XCTAssertNil(block.text)
            XCTAssertEqual(block.hand, .right)
            XCTAssertEqual(block.color, "#2ECC71")
        }
        XCTAssertEqual(Set(server.requests().map(\.path)), ["/v2/palmistry/ai-reading"])
        let first = try sent()
        XCTAssertEqual(first["image"] as? String, photo.base64EncodedString())
        XCTAssertEqual(first["hand"] as? String, "right")
        XCTAssertEqual(first["overlay"] as? Bool, true)
        XCTAssertNil(first["depth"])
    }

    func testADeepReadingAnswersAQuestionWithTheBirthChart() async throws {
        reply(#"{"success":true,"data":{"readingId":"palm_1","depth":"deep","answer":"Haan, agle saal."}}"#)
        let birth = PalmBirth(datetime: "1990-05-15T10:30:00", latitude: 28.6, longitude: 77.2, timezone: "+05:30")
        let reading = try await palm().read(
            photo, deep: true, question: "shadi kb hogi btaiye", birth: birth, idempotencyKey: "one")
        XCTAssertEqual(reading.answer, "Haan, agle saal.")
        XCTAssertEqual(
            try sent(),
            [
                "image": photo.base64EncodedString(), "depth": "deep", "question": "shadi kb hogi btaiye",
                "birthDetails": ["datetime": "1990-05-15T10:30:00", "latitude": 28.6, "longitude": 77.2, "timezone": "+05:30"],
            ] as NSDictionary)
        XCTAssertEqual(server.requests()[0].headers["Idempotency-Key"], "one")
    }

    func testARefusedQuestionStillShowsItsAnswer() async throws {
        reply(#"{"success":true,"billing":{"charged":0},"data":{"finishReason":"filtered","answer":"I cannot answer that."}}"#)
        let reading = try await palm().read(photo, deep: true, question: "a question")
        XCTAssertNil(reading.readingId)
        XCTAssertEqual(reading.answer, "I cannot answer that.")
    }

    func testBothHandsGoInOneReading() async throws {
        reply(#"{"success":true,"data":{"readingId":"palm_2"}}"#)
        _ = try await palm().read(left: photo, right: photo, writesWith: .left, language: "hi")
        let image = photo.base64EncodedString()
        XCTAssertEqual(
            try sent(),
            [
                "images": [["image": image, "hand": "left"], ["image": image, "hand": "right"]],
                "dominantHand": "left", "language": "hi",
            ] as NSDictionary)
    }

    func testAPhotoThatCannotBeReadSaysHowToTakeABetterOne() async throws {
        reply(
            #"{"success":false,"code":"PALM_NOT_DETECTED","error":"no palm","data":{"retakeTips":["हथेली सीधी रखें।"],"#
                + #""display":{"direction":"ltr","blocks":[{"id":"issue","type":"text","text":"यह हाथ का पिछला भाग है।"}]}}}"#,
            status: 422)
        do {
            _ = try await palm().read(photo, language: "hi")
            XCTFail("a photo that is not a palm must throw")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.code, "PALM_NOT_DETECTED")
            XCTAssertEqual(error.retakeTips, ["हथेली सीधी रखें।"])
            XCTAssertEqual(error.palmDisplay?.blocks.first?.text, "यह हाथ का पिछला भाग है।")
        }
        XCTAssertEqual(server.requests().count, 1)
    }

    func testAnEmptyPhotoIsNotSent() async throws {
        do {
            _ = try await palm().read(Data())
            XCTFail("an empty photo must throw")
        } catch is VedikaApiError {}
        XCTAssertTrue(server.requests().isEmpty)
    }

    func testAQuestionAboutAReadingTakesTheTalkBeforeIt() async throws {
        reply(
            #"{"success":true,"billing":{"charged":0.01},"data":{"answer":"உங்கள் இதய ரேகை","status":"answered","#
                + #""basedOn":[{"key":"line:heart","name":"இதய ரேகை","visible":true}],"followUps":["அடுத்து?"]}}"#)
        let answer = try await palm().ask("palm_1", "என் காதல்?", history: [(question: "Hi", answer: "Hello")])
        XCTAssertEqual(answer.text, "உங்கள் இதய ரேகை")
        XCTAssertEqual(answer.basedOn, ["இதய ரேகை"])
        XCTAssertEqual(answer.followUps, ["அடுத்து?"])
        XCTAssertEqual(
            try sent(),
            [
                "readingId": "palm_1", "question": "என் காதல்?",
                "history": [["role": "user", "content": "Hi"], ["role": "assistant", "content": "Hello"]],
            ] as NSDictionary)
    }

    func testTheReportIsAFile() async throws {
        let pdf = Data("%PDF-1.7".utf8)
        reply(#"{"success":true,"data":{"pdfBase64":"\#(pdf.base64EncodedString())","pageCount":8}}"#)
        reply(#"{"success":true,"data":{"finishReason":"filtered","answer":"Withheld."}}"#)
        let file = try await palm().reportPDF("palm_1", language: "ta", name: "Asha", branding: ["name": "My app"])
        XCTAssertEqual(file, pdf)
        XCTAssertEqual(
            try sent(), ["readingId": "palm_1", "lang": "ta", "name": "Asha", "branding": ["name": "My app"]] as NSDictionary)
        do {
            _ = try await palm().reportPDF("palm_1")
            XCTFail("a withheld report must throw")
        } catch let error as VedikaApiError {
            XCTAssertEqual(error.message, "Withheld.")
        }
    }

    func testReadingsAreComparedSetBesideTheChartAndDeleted() async throws {
        for _ in 0..<3 { reply(#"{"success":true,"data":{"deleted":true}}"#) }
        _ = try await palm().compatibility("palm_1", "palm_2", language: "hi", nameA: "A", nameB: "B")
        _ = try await palm().withChart("palm_1", birth: PalmBirth(datetime: "1990-05-15T10:30:00", latitude: 1, longitude: 2))
        try await palm().deleteReading("palm_1")
        XCTAssertEqual(
            server.requests().map(\.path),
            ["/v2/palmistry/compatibility", "/v2/palmistry/with-chart", "/v2/palmistry/delete-reading"])
        XCTAssertEqual(
            try sent(1), ["readingId": "palm_1", "datetime": "1990-05-15T10:30:00", "latitude": 1, "longitude": 2] as NSDictionary)
    }
}
