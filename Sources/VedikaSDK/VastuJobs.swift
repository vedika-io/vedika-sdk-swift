import Foundation

/// One item to queue: a unique `id` (1-128 bytes, no surrounding spaces) and its operation `input`.
public struct VastuJobsRequestItem: VastuEncodable {
    public var id: String
    public var input: any VastuRequest
    public init(id: String, input: any VastuRequest) { self.id = id; self.input = input }
    public var dictionary: [String: Any] { ["id": id, "input": input.dictionary] }
}

/// One flat of a building: the name of its plan under `plans`, and how the flat stands against it.
public struct VastuJobsFlat: VastuRequest {
    public var plan: String
    /// Left and right of the drawing are changed over. A flat is mirrored first and turned after.
    public var mirrored: Bool
    /// How far the flat is turned clockwise, from 0 up to 360 degrees.
    public var turnedDeg: Double
    /// The other fields of the operation, such as `inputSource`.
    public var fields: [String: Any]
    public init(plan: String, mirrored: Bool = false, turnedDeg: Double = 0, fields: [String: Any] = [:]) {
        self.plan = plan; self.mirrored = mirrored; self.turnedDeg = turnedDeg; self.fields = fields
    }
    public var dictionary: [String: Any] {
        var result = fields
        result["plan"] = plan
        if mirrored || turnedDeg != 0 { result["placed"] = ["mirrored": mirrored, "turnedDeg": turnedDeg] as [String: Any] }
        return result
    }
}

/// Queue 1 to 1,000 assessments, plan analyses or reports (`POST /v2/astrology/vastu/jobs`). The submit
/// needs a caller-retained idempotency key: the same key and body return the
/// same job, a different body under the same key is refused with 409.
public struct VastuJobsRequest: VastuRequest {
    public var operation: String
    public var items: [VastuJobsRequestItem]
    /// An active webhook on this account that receives the job's final event.
    public var webhookId: String?
    /// Plans that several items share, by a name you choose. A `VastuJobsFlat` names one.
    public var plans: [String: [String: Any]]?
    public init(items: [VastuJobsRequestItem], webhookId: String? = nil, operation: String = "assessments", plans: [String: [String: Any]]? = nil) {
        self.items = items; self.webhookId = webhookId; self.operation = operation; self.plans = plans
    }
    public var dictionary: [String: Any] {
        var result: [String: Any] = ["operation": operation, "items": items.map { $0.dictionary }]
        if let webhookId { result["webhookId"] = webhookId }
        if let plans { result["plans"] = plans }
        return result
    }
}

/// A completed item's portable artifact. Access is scoped to its job owner.
public struct VastuJobArtifact {
    public let raw: [String: Any]
    public init(raw: [String: Any]) { self.raw = raw }
    public var artifactId: String { (raw["artifactId"] as? String)! }
    public var jobId: String { (raw["jobId"] as? String)! }
    public var itemId: String { (raw["itemId"] as? String)! }
    public var contentType: String { (raw["contentType"] as? String)! }
    public var filename: String { (raw["filename"] as? String)! }
    public var content: String { (raw["content"] as? String)! }
}

/// One finished item. `status` is the HTTP status the single-item call would have returned.
public struct VastuJobResultItem {
    public let raw: [String: Any]
    public init(raw: [String: Any]) { self.raw = raw }
    public var id: String { (raw["id"] as? String)! }
    public var index: Int { vastuJobInt(raw["index"])! }
    public var status: Int { vastuJobInt(raw["status"])! }
    /// Failure code such as INVALID_INPUT or INSUFFICIENT_BALANCE; nil on success.
    public var code: String? { raw["code"] as? String }
    /// The exact single-item response envelope, including its billing block.
    public var response: [String: Any] { (raw["response"] as? [String: Any]) ?? [:] }
    public var artifacts: [VastuJobArtifact] {
        ((raw["artifacts"] as? [[String: Any]]) ?? []).map { VastuJobArtifact(raw: $0) }
    }
}

private func vastuJobInt(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

extension VastuJobResultsData {
    /// The finished items of this page, typed.
    public var items: [VastuJobResultItem] {
        ((raw["results"] as? [[String: Any]]) ?? []).map { VastuJobResultItem(raw: $0) }
    }
}

public struct VastuJobSubmitResponse {
    public let success: Bool
    public let data: VastuJobSubmitData
    public let raw: [String: Any]
}

public struct VastuJobStatusResponse {
    public let success: Bool
    public let data: VastuJobStatusData
    public let raw: [String: Any]
}

public struct VastuJobResultsResponse {
    public let success: Bool
    public let data: VastuJobResultsData
    public let raw: [String: Any]
}

/// A job id as the server issues it: `vjob_` and 32 lowercase hex digits.
func isValidVastuJobId(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count == 37, bytes.starts(with: Array("vjob_".utf8)) else { return false }
    return bytes.dropFirst(5).allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
}

func requireVastuJobId(_ value: String) throws -> String {
    guard isValidVastuJobId(value) else {
        throw VedikaApiError("jobId must be the vjob_... id returned when the job was submitted")
    }
    return value
}

/// The shape of a job path under `/v2/astrology/vastu/`:
/// `jobs/{id}` and `jobs/{id}/results` are GET, `jobs/{id}/cancel` is POST.
func vastuJobPath(_ path: String) -> (id: String, suffix: String)? {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count >= 2, parts.count <= 3, parts[0] == "jobs" else { return nil }
    if parts.count == 3 && parts[2] != "results" && parts[2] != "cancel" { return nil }
    return (parts[1], parts.count == 3 ? parts[2] : "")
}
