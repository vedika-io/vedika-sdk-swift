import Foundation

/// Left or right.
public enum PalmHand: String {
    case left
    case right
}

/// One block of a palm reading, or of the advice for a better photo. Show the blocks in their
/// order: the `title`, the `text`, each of the `parts`, each of the `items`. What a block does not
/// have is nil or empty.
public struct PalmBlock {
    /// A labelled piece of a block, for example what the palm shows and what it means.
    public struct Part {
        public let label: String
        public let text: String
    }

    /// `overview`, `line_heart`, `answer` and so on.
    public let id: String
    public let type: String
    public let title: String?
    public let text: String?
    public let parts: [Part]
    public let items: [String]
    /// The hand this block is about, when two hands were read.
    public let hand: PalmHand?
    /// The line this block is about, for example `heart`.
    public let lineKey: String?
    /// The colour of that line in the traced photo, for example `#2ECC71`.
    public let color: String?
    /// The block as the API sent it.
    public let raw: [String: Any]

    init(_ raw: [String: Any]) {
        self.raw = raw
        id = raw["id"] as? String ?? ""
        type = raw["type"] as? String ?? ""
        title = raw["title"] as? String
        text = raw["text"] as? String
        parts = (raw["parts"] as? [[String: Any]] ?? []).map {
            Part(label: $0["label"] as? String ?? "", text: $0["text"] as? String ?? "")
        }
        items = raw["items"] as? [String] ?? []
        hand = (raw["hand"] as? String).flatMap(PalmHand.init)
        lineKey = raw["lineKey"] as? String
        color = raw["color"] as? String
    }
}

/// Something to show on a page: its blocks, and which way its language is written.
public struct PalmDisplay {
    public let blocks: [PalmBlock]
    public let isRightToLeft: Bool

    init?(_ data: Any?) {
        guard let display = (data as? [String: Any])?["display"] as? [String: Any],
            let blocks = display["blocks"] as? [[String: Any]]
        else { return nil }
        self.blocks = blocks.map(PalmBlock.init)
        isRightToLeft = display["direction"] as? String == "rtl"
    }
}

/// A palm reading. Keep `readingId`: for 30 days it is how you ask about this reading, compare it,
/// make its report or delete it.
public struct PalmReading {
    /// nil when the question of a deep reading was refused: then no reading was made, nothing was
    /// charged and `answer` says why. Show it.
    public let readingId: String?
    /// The first lines of the reading, for a list or a notification.
    public let summary: String?
    /// The answer to the question that was sent with a deep reading.
    public let answer: String?
    /// The whole reading, ready to show.
    public let display: PalmDisplay?
    /// The photo with its lines drawn on it (JPEG), when you asked for `tracedPhoto`.
    public let tracedPhoto: Data?
    /// Advice for a better photo, when this one was only just good enough.
    public let retakeTips: [String]
    /// Every field of the reading: `lines`, `mounts`, `fingers`, `reading` and the rest.
    public let data: [String: Any]
    /// What the call was charged, in USD.
    public let charged: Double?

    /// Reads the reply of `/v2/palmistry/ai-reading`, also one that your own server passed on.
    public init(response: [String: Any]) throws {
        let data = response["data"] as? [String: Any] ?? [:]
        readingId = data["readingId"] as? String
        answer = data["answer"] as? String
        guard readingId != nil || answer != nil else {
            throw VedikaApiError("The reply holds no palm reading", body: response)
        }
        self.data = data
        summary = data["summary"] as? String
        display = PalmDisplay(data)
        tracedPhoto = ((data["overlay"] as? [String: Any])?["data"] as? String).flatMap { Data(base64Encoded: $0) }
        retakeTips = data["retakeTips"] as? [String] ?? []
        charged = chargedUsd(response)
    }
}

/// The answer to a question about a reading.
public struct PalmAnswer {
    public let text: String
    /// `answered`, `not_shown` (the palm does not show it) or `safety`.
    public let status: String
    /// The names of the lines and mounts the answer rests on.
    public let basedOn: [String]
    /// Questions the person could ask next.
    public let followUps: [String]
    public let data: [String: Any]
    public let charged: Double?

    /// Reads the reply of `/v2/palmistry/ask`.
    public init(response: [String: Any]) throws {
        guard let data = response["data"] as? [String: Any], let text = data["answer"] as? String else {
            throw VedikaApiError("The reply holds no answer", body: response)
        }
        self.data = data
        self.text = text
        status = data["status"] as? String ?? ""
        basedOn = (data["basedOn"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        followUps = data["followUps"] as? [String] ?? []
        charged = chargedUsd(response)
    }
}

/// The birth details a palm answer or report can use beside the palm.
public struct PalmBirth {
    /// Date and time of birth, for example `1990-05-15T10:30:00`.
    public let datetime: String
    public let latitude: Double
    public let longitude: Double
    /// `+05:30` or a zone name such as `Asia/Kolkata`.
    public let timezone: String?

    public init(datetime: String, latitude: Double, longitude: Double, timezone: String? = nil) {
        self.datetime = datetime
        self.latitude = latitude
        self.longitude = longitude
        self.timezone = timezone
    }

    var fields: [String: Any] {
        var fields: [String: Any] = ["datetime": datetime, "latitude": latitude, "longitude": longitude]
        if let timezone { fields["timezone"] = timezone }
        return fields
    }
}

extension VedikaApiError {
    /// What to tell the person when their photo could not be read (`PALM_NOT_DETECTED` or
    /// `PALM_IMAGE_UNCLEAR`, never charged): the reason and how to take a better photo, as blocks
    /// in the language of the request.
    public var palmDisplay: PalmDisplay? { PalmDisplay(body?["data"]) }

    /// How to take a better photo, one line each.
    public var retakeTips: [String] { (body?["data"] as? [String: Any])?["retakeTips"] as? [String] ?? [] }
}

/// Palm reading from a photo.
///
/// A photo is the bytes of a JPEG, PNG, WebP or GIF of up to 5 MB. An iPhone keeps photos as HEIC,
/// which the API does not take: send `image.jpegData(compressionQuality: 0.9)`. The API does not
/// keep the photo. A photo that cannot be read throws and is not charged (see
/// `VedikaApiError.palmDisplay`). `language` is one of the 31 codes, for example `en`, `hi`,
/// `hinglish` or `ta`. Pass your own `idempotencyKey` when you may send the same call again after
/// your app was closed: it is then charged once.
public final class PalmistryService {
    private static let base = "/v2/palmistry"
    private let client: VedikaClient

    init(client: VedikaClient) { self.client = client }

    /// Reads one palm.
    ///
    /// `deep` is a closer, longer reading at its own price; it can take up to 110 seconds, so leave
    /// the client's `timeout` at 120 or more. Only a deep reading takes a `question` (3 to 500
    /// characters); with `birth` the answer rests on the birth chart too.
    public func read(
        _ photo: Data, hand: PalmHand? = nil, language: String? = nil, deep: Bool = false, question: String? = nil,
        birth: PalmBirth? = nil, tracedPhoto: Bool = false, idempotencyKey: String? = nil
    ) async throws -> PalmReading {
        var body: [String: Any] = ["image": try VedikaClient.encodeImage(photo)]
        if let hand { body["hand"] = hand.rawValue }
        if tracedPhoto { body["overlay"] = true }
        return try await reading(body, language, deep, question, birth, idempotencyKey)
    }

    /// Reads both hands of one person together and says how they differ. `writesWith` is the hand
    /// the person writes with.
    public func read(
        left: Data, right: Data, writesWith: PalmHand? = nil, language: String? = nil, deep: Bool = false,
        question: String? = nil, birth: PalmBirth? = nil, idempotencyKey: String? = nil
    ) async throws -> PalmReading {
        var body: [String: Any] = [
            "images": [
                ["image": try VedikaClient.encodeImage(left), "hand": "left"],
                ["image": try VedikaClient.encodeImage(right), "hand": "right"],
            ]
        ]
        if let writesWith { body["dominantHand"] = writesWith.rawValue }
        return try await reading(body, language, deep, question, birth, idempotencyKey)
    }

    /// Answers a question from a reading, without a photo. Without a `language` the answer is in
    /// the language of the question. `history` holds the earlier questions and answers, oldest first.
    public func ask(
        _ readingId: String, _ question: String, language: String? = nil,
        history: [(question: String, answer: String)] = [], idempotencyKey: String? = nil
    ) async throws -> PalmAnswer {
        var body: [String: Any] = ["readingId": readingId, "question": question]
        if let language { body["language"] = language }
        if !history.isEmpty {
            body["history"] = history.flatMap {
                [["role": "user", "content": $0.question], ["role": "assistant", "content": $0.answer]]
            }
        }
        return try PalmAnswer(response: await post("ask", body, idempotencyKey))
    }

    /// The PDF report of a reading, ready to save or share. `name` is printed on it. `branding`
    /// takes `name`, `logoBase64` or `logoUrl`, and `accentColor`.
    public func reportPDF(
        _ readingId: String, language: String? = nil, name: String? = nil, branding: [String: Any]? = nil,
        birth: PalmBirth? = nil, idempotencyKey: String? = nil
    ) async throws -> Data {
        var body: [String: Any] = ["readingId": readingId]
        if let language { body["lang"] = language }
        if let name { body["name"] = name }
        if let branding { body["branding"] = branding }
        if let birth { body["includeChart"] = birth.fields }
        let reply = try await post("report-pdf", body, idempotencyKey)
        let data = reply["data"] as? [String: Any]
        guard let text = data?["pdfBase64"] as? String, let pdf = Data(base64Encoded: text), !pdf.isEmpty else {
            // A report that was withheld comes with the reason in place of the file, and is free.
            throw VedikaApiError(data?["answer"] as? String ?? "The reply holds no PDF", body: reply)
        }
        return pdf
    }

    /// Compares the palms of two people from their two readings.
    public func compatibility(
        _ readingIdA: String, _ readingIdB: String, language: String? = nil, nameA: String? = nil,
        nameB: String? = nil, idempotencyKey: String? = nil
    ) async throws -> [String: Any] {
        var body: [String: Any] = ["readingIdA": readingIdA, "readingIdB": readingIdB]
        if let language { body["language"] = language }
        if let nameA { body["nameA"] = nameA }
        if let nameB { body["nameB"] = nameB }
        return try await post("compatibility", body, idempotencyKey)
    }

    /// Sets a reading beside the person's birth chart.
    public func withChart(
        _ readingId: String, birth: PalmBirth, language: String? = nil, idempotencyKey: String? = nil
    ) async throws -> [String: Any] {
        var body = birth.fields
        body["readingId"] = readingId
        if let language { body["language"] = language }
        return try await post("with-chart", body, idempotencyKey)
    }

    /// Deletes a reading before its 30 days are over. Free.
    @discardableResult
    public func deleteReading(_ readingId: String) async throws -> [String: Any] {
        try await post("delete-reading", ["readingId": readingId], nil)
    }

    private func reading(
        _ start: [String: Any], _ language: String?, _ deep: Bool, _ question: String?, _ birth: PalmBirth?,
        _ key: String?
    ) async throws -> PalmReading {
        var body = start
        if let language { body["language"] = language }
        if deep { body["depth"] = "deep" }
        if let question { body["question"] = question }
        if let birth { body["birthDetails"] = birth.fields }
        return try PalmReading(response: await post("ai-reading", body, key))
    }

    private func post(_ call: String, _ body: [String: Any], _ key: String?) async throws -> [String: Any] {
        try await client.post("\(Self.base)/\(call)", body: body, idempotencyKey: key)
    }
}

private func chargedUsd(_ response: [String: Any]) -> Double? {
    ((response["billing"] as? [String: Any])?["charged"] as? NSNumber)?.doubleValue
}
