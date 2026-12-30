# Vedika Swift SDK

Native Swift client for the [Vedika](https://vedika.io) astrology API: questions, palm
readings from a photo, Vastu and the AR view. URLSession only, no external dependencies.

This repository is a mirror. The source of truth is the Swift package in the Vedika
monorepo; the package lives here at the repository root because SwiftPM cannot
resolve a package from a subdirectory of a larger repository.

## Ask a question

```swift
let client = try VedikaClient(apiKey: key)  // on your server or a loopback proxy
let answer = try await client
    .streamQuestion("Career kaisa rahega?", birthDetails: birth)
    .finalAnswer { event in if let text = event.text { print(text, terminator: "") } }

if let ask = answer.askUser, let id = answer.conversationId {
    let pick = ask.questions[0].options[0].label
    _ = try await client.replyToAskUser([pick], conversationId: id, birthDetails: birth).finalAnswer()
}
```

`ask` returns the whole reply at once. Leaving the `for try await` loop, or
cancelling its task, stops the request. Photos go in `images` (base64, data URI
or https URL). `VedikaClient.encodeImage(data)` turns
photo bytes into that base64.

A question also takes `systemPrompt` (your own instructions), `promptSystem`,
`responseFormat` with `responseSchema`, `webSearch` and `thinkingSummary`.
`VedikaAnswer(response:)` reads the reply of `ask`, with the same fields a
streamed answer has.

`ask` and `streamQuestion` also take `maxTokens`, `effort`, `model`, `thinking`, `detail`, `stop` and
`idempotencyKey`, your own key that makes a repeat of the same request safe:

```swift
let reply = try await client.ask(
    question, birthDetails: birth, maxTokens: 2000, idempotencyKey: savedKey)
```

## Files, charts and your own tools

```swift
let reading = try Data(contentsOf: fileURL)
let reply = try await client.ask(
    "What did this reading say about my career, and does my chart agree?",
    birthDetails: birth,
    attachments: [VedikaFile(mediaType: "application/pdf", data: reading, title: "reading-2024.pdf")],
    show: ["chart", "card"])  // what your app can show
let answer = VedikaAnswer(response: reply)
for chart in answer.charts { showPicture(chart.dataUrl, chart.alt) }  // an SVG data URL
```

A PDF can also go by link: `VedikaFile(url: "https://...", title: "reading.pdf")`.
`answer.cards`, `answer.webSearch` (with `webSearch: true`) and
`answer.limitedReason` sit beside the words too.

A stream also sends your tool's input as it is written, in
`tool_use_delta` events; run calls only from `tool_use`.

Name your own tools in `tools`. When the answer needs one, the turn stops and
the calls come back in `answer.toolCalls`. Run them, then send the same question
again with the results. The first request's tools stay in force.

`toolChoice` says which tool may or must be called, such as `["type": "auto"]`.
`extra` holds other keys of a tool, such as `strict`. A tool type of the model
API that your app runs needs no schema:
`VedikaTool(type: "bash_20250124", name: "bash")`. The model API's `computer_toolset_20260801` and `browser_toolset_20260801` take no name (`VedikaTool(type: "computer_toolset_20260801")`), their calls carry `toolsetName`, and a tool type can start `bash_`, `text_editor_`, `computer_`, `browser_`, `memory_` or `wait_`.

```swift
if let calls = answer.toolCalls {
    _ = try await client.ask(
        question, birthDetails: birth, toolTurnId: calls.turnId,
        toolResults: [VedikaToolResult(toolUseId: calls.calls[0].id, content: dates)])
}
```

Files are a PDF or plain text. A PDF holds at most 600 pages and has no password, and everything you send must fit in 1,000,000 tokens. We add no other limit beyond the 25 MB request body. A Pro
Ultra question takes up to 600 photos, 10 MB each as base64; photos and files sent as data share the 25 MB body. Tool names are 1 to 128 letters, digits, `_` or `-`,
and a tool's input schema can be any schema the model API takes. A tool call's input is what the model wrote: check
it before you use it. Every new request gets a new answer; only a repeat of the same
request with the same `Idempotency-Key` within 6 hours returns the same answer, free. The max tokens setting goes up
to 128,000 there and covers thinking and the written answer together, so leave room for both. Both are
billed as output.

The model writes finished files with code: a CSV, or a Word, Excel, PowerPoint or PDF file when `container`
names that skill (`docx`, `xlsx`, `pptx` or `pdf`). Each skill needs only its `skill_id`. `container` goes with a
question as you write it. The files come in `answer.files`, each with its `id`, `title`, `mimeType` and
`sizeBytes`; on a stream each one is a `file` event, and `finalAnswer()` collects them. `downloadFile` returns
the bytes. A file is stored until you delete it with `DELETE /v1/files/{id}`.

```swift
let reply = try await client.ask(
    "Make my chart a PDF", birthDetails: birth,
    container: ["skills": [["skill_id": "pdf"]]])
for file in VedikaAnswer(response: reply).files {
    let bytes = try await client.downloadFile(file.id)
    save(bytes, as: file.title)
}
```

## Read a palm

```swift
do {
    let photo = image.jpegData(compressionQuality: 0.9)!  // an iPhone's HEIC is not taken
    let reading = try await client.palmistry.read(photo, hand: .right, language: "hi", tracedPhoto: true)
    show(reading.display)                                 // the whole reading
    if let data = reading.tracedPhoto { photoView.image = UIImage(data: data) }  // its lines drawn on it
} catch let error as VedikaApiError where error.palmDisplay != nil {
    show(error.palmDisplay)                               // what is wrong with the photo; not charged
}

func show(_ page: PalmDisplay?) {
    for block in page?.blocks ?? [] {
        if let title = block.title { addTitle(title, colour: block.color) }
        if let text = block.text { addText(text) }
        for part in block.parts { addText(part.label + ": " + part.text) }
        for item in block.items { addBullet(item) }
    }
}
```

The same loop shows a reading and the advice for a better photo, in the language you asked for. Every
other field is in `reading.data`. `read(left:right:)` reads both hands together. `deep: true` is a
closer reading at its own price, which also answers a `question`, with the birth chart if you send
`birth`. Then, with `reading.readingId`:

```swift
let answer = try await client.palmistry.ask(id, "shadi kb hogi btaiye")
let pdf = try await client.palmistry.reportPDF(id, language: "hi", name: "Asha")
```

`compatibility`, `withChart` and `deleteReading` are there too. In an app, send the photo to your own
server, call Vedika there, and hand the reply to `PalmReading(response:)` in the app.

## Memory for each of your users

Send your own id for the end user as `memoryUserId`. With memory across chats on
for the key (dashboard, AI defaults), the next chat can use what was saved for
that id.

```swift
let saved = try await client.getMemory("user_42")  // saved["text"]
_ = try await client.replaceMemory("user_42", text: "Prefers short answers in Hindi.")
try await client.deleteMemory("user_42")
try await client.deleteConversation(conversationId)
```

## Install

```swift
.package(url: "https://github.com/vedika-io/vedika-sdk-swift.git", from: "1.9.0")
```

Then add `VedikaSDK` to your target's dependencies. For the coached RoomPlan
screen, encrypted offline capture queue and overlay relocalization gate, also add
`.product(name: "VedikaRoomCapture", package: "vedika-sdk-swift")` and
`import VedikaRoomCapture`.

`RoomCaptureScanView` and `RoomCaptureScanModel` require iOS 16+ and RoomPlan.
`CaptureOutbox`, `CaptureKeychain`, `CaptureSyncState`, `QueuedCapture`,
`CaptureUploadAdapter`, `OverlayRelocalizationGate`, `CaptureLocalMetadata` and
`LocalWorldMapReference` are in `VedikaRoomCapture`. `LocalWorldMapStore`,
`LocalWorldMapStore.evaluate` and `RelocalizedOverlay` are iOS-only.
`NativeAttestation`, `NativeAttestationChallenge` and `AttestationCanonicalJSON`
provide challenge/body binding; `AppAttestCaptureProof` requires iOS DeviceCheck.
Physical scanning, compass accuracy and map restoration still require device
acceptance. Synthetic replay does not prove physical accuracy.

Platforms: iOS 15+, macOS 12+ (`URLSession.data(for:)` async needs that floor).

### CocoaPods

From 1.4.2 the API client, Vastu service and AR view are also a pod:

```ruby
pod 'VedikaSDK', '~> 1.4'
```

The pod is `VedikaSDK` only. `VedikaRoomCapture` (RoomPlan capture, the encrypted offline queue and the
relocalization gate) is a second SwiftPM module and stays SwiftPM only.

## Use

```swift
import VedikaSDK

let client = try VedikaClient(apiKey: "vk_live_...")
let audit = try await client.vastu.auditSingleRoom(roomType: "kitchen", zone: "NE")
print(audit.score ?? 0)
```

## iPhone room scanner (1.1.0)

`VedikaSDK` now includes a native room scanner for iOS. It captures a room with
RoomPlan on LiDAR iPhones and falls back to ARKit plane raycasts (corners tapped by
hand) elsewhere, then uploads a `vedika.roomCapture/1` through the existing Vastu
client. `RoomCaptureAvailability.currentPath()` tells you which path a device can run.
The geometry core is plain Swift and is tested on macOS. The RoomPlan and ARKit parts
are iOS-only and need a physical device with LiDAR for the RoomPlan path.

Add `NSCameraUsageDescription` (and `NSLocationWhenInUseUsageDescription` for the true
heading sample) to your app's Info.plist.

## Ask about a report PDF (1.3.0)

```swift
let upload = try await client.vastu.uploadVastuReport(pdfData, idempotencyKey: savedKey)
let answer = try await client.vastu.askVastuReport(
    "Is my kitchen placement good?",
    reportRef: VastuReportRef(id: upload["uploadId"] as! String))
```

Keep `savedKey` and reuse it on a retry: the upload is billed once per key.
Follow-ups pass `conversationId` from the first answer.

## Pin zones to the floor (1.3.2)

`VedikaRoomCapture` adds `PinnedFloorOverlayRenderer`, which draws the returned
Vastu zone boundaries on the floor of a live AR session. Freeze a
`FloorPlanAnchorTransform` from the capture's `frame.planToWorld` (it already
holds the one north correction) and the original floor anchor's
`FloorAnchorPose`. Build `FloorOverlayPolygon` values from the zone boundaries
the API returned. Then create the renderer on the main actor with the same
session, the saved floor anchor ID and the map reference. Mount its `view` and
keep the renderer alive.

Each frame, the renderer moves the frozen geometry by the current floor anchor
pose. It hides the overlay when frames are stale or duplicated, the anchor or
landmarks are missing, the pose is invalid, tracking is lost or the map
disagrees. It shows again only after three matching frames of current physical
landmarks. Saved screen pixels are not observations. iOS only. Real-phone
accuracy is not yet measured.

## Save scans and pin remedies (1.4.0)

The existing typed `VastuScansSaveRequest`, `VastuScanResponse<VastuScansSaveData>`
and `RoomCaptureUploader.saveCapture` follow the account-save contract. A save
uses a retained `scanId` and identical content as its retry identity. The API
rejects `Idempotency-Key` headers on scan routes. Account saves are billed;
`data.persistence == "account-store"` confirms storage. `"preview-only"` is a
synthetic sandbox response and stores nothing.

Opt into saving an offline capture when enqueueing it:

```swift
let save = try CaptureSaveOptions(
    scanId: retainedScanId, propertyId: propertyId,
    title: "Living room", retentionDays: 7)
let body = try JSONSerialization.data(
    withJSONObject: VastuArRoomCaptureRequest(capture: capture).dictionary)
try await outbox.enqueue(body: body, idempotencyKey: retainedUploadKey,
                         saveAfterUpload: save)
try await CaptureUploadAdapter.flush(outbox, service: client.vastu,
                                    isOnline: { connectivityAvailable })
```

The encrypted queue freezes the save settings with the upload body. It checkpoints
upload success before saving; a save failure, cancellation or app restart retries
only the save with the same `scanId`. A conflict stays failed. Editing the capture
or save settings requires a new queue identity and a new scan ID. Never reuse a
scan ID for another capture, including after storage expires. `synced` means both operations
succeeded for an opted-in entry. Keep one owner per outbox file.


New outbox snapshots use an authenticated version-two format. Version 1.4.0 reads
older version-one queues; older SDKs refuse newer files. Keep queue files and keys
when upgrading. Finish a new queue before downgrading the app, or reopen it with
version 1.4.0 or later.

For registered apps, pass separate `prepareProof` and `prepareSaveProof` callbacks
to `CaptureUploadAdapter.flush`. Bind their unchanged bodies through
`NativeAttestation.digest` or `AppAttestCaptureProof.proof` using operation
`"ar/room-capture"` and `"scans/save"`, respectively. Fetch a fresh challenge for
each operation/attempt. Short-lived proofs are excluded from the durable file.
`CaptureSaveOptions.request(capture:)` also builds the existing typed save request.

To place returned remedies, build `RemedyFloorOverlay(capture:response:catalog:)`
from the original capture and its upload response. The adapter uses `rooms`,
`audit.defects`, `planAnalysis.defects`, `anchorRecommendations.anchors` and
optional remedy catalogs, matching the public floor scene. It preserves full
advice and its separate remedy source in `placements`; a missing remedy source
is explicitly reported. It creates no new advice or north correction. Concave
room markers remain inside the scanned polygon. Voids and multiple levels require
separate supported floor geometry.

On iOS 16+, pass `remedies:` to `PinnedFloorOverlayRenderer` with the existing
`FloorPlanAnchorTransform`, original `FloorAnchorPose`, saved floor anchor ID,
map reference, session ID and north revision. Optional zone polygons share that
same renderer. The renderer's per-frame relocalization, stale-frame and tracking
loss gates hide both zones and remedies when uncertain. Display full advice and
`sourceLabel` from `placements` alongside the numbered floor markers.
Geometry tests run on macOS; the ARKit renderer runs only on iOS.
Real-phone accuracy is not yet measured.

## Scan two floors and merge

Scan each floor on its own, record its floor index before scanning, and measure
its elevation above the building datum. RoomPlan records each room's story.
For an ARKit corner scan, pass the floor to
`ARKitCornerCaptureController(captureId:floorIndex:)` or
`RoomCaptureModel(_:floorIndex:)` (ground 0, basements -1 to -3, upper floors
up to 9); every room of that scan records it. `FloorMerge` stacks scans by this
index without relabelling, so two corner scans left at the default 0 are refused
as the same floor (unreleased: before this, a corner scan always recorded 0). Then pick the same stair (or measured
door) points on both plans and call `FloorMerge.merge`, which posts
`ar/capture-merge`. Available from 1.4.2.

A "merge floors" screen can drive `FloorMergeSession`: `addFloor(_:elevationM:)`,
`addPick(captureId:reference:next:)`, `canMerge`, `status`, `prepare()` and `merge(service:idempotencyKey:)`.
It only collects the floors and picked points; `FloorMerge` still validates them and refuses a bad link
before anything is sent. Available from 1.4.2, like `FloorMerge`.

```swift
let input = FloorMergeInput(
    scans: [FloorScan(capture: ground, elevationM: 0), FloorScan(capture: first, elevationM: 3.2)],
    links: [
        FloorLink(toCaptureId: first.captureId, kind: .stair, points: [ // the same spot: reference plan, then first-floor plan, metres
            SharedFloorPoint(reference: FloorPoint(x: 2, y: 1), next: FloorPoint(x: 0.8, y: 0.6)),
            SharedFloorPoint(reference: FloorPoint(x: 2, y: 3), next: FloorPoint(x: 0.8, y: 2.6)),
            SharedFloorPoint(reference: FloorPoint(x: 4, y: 2), next: FloorPoint(x: 2.8, y: 1.6)),
        ])
    ],
    toleranceM: 0.05)
let result = try await FloorMerge.merge(service: client.vastu, input: input, idempotencyKey: retainedKey)
result.building.floorStack      // both floors, one building
result.registration.describe()  // the stated shared-point error
```

- The first scan is the reference floor. Every other floor needs one link of at
  least 3 shared points (the wire minimum is 2; 3 gives a check beyond a
  baseline). Points must lie inside their own floor's outline and be at least
  0.1 m apart on both floors.
- `FloorMerge.prepare(_:)` builds and validates the request with no network
  call. A bad link throws `FloorMergeRefused` (`reason` is a `FloorMergeRefusal`)
  before anything is sent, so nothing is billed: fewer than two floors, an
  unknown or duplicate link, a duplicate floor index, capture id or elevation,
  too few or non-finite points, points outside the floor, or an error above
  `toleranceM`.
- The API links only captures on the same floor, so the shared points become one
  floor frame per floor (`floors[].originXY`) and `links` is empty. The merge is
  translation only: each scan's recorded true north is kept and there is no
  scale change.
- The call is billed. Keep `idempotencyKey` (1-256 visible ASCII characters) and
  reuse it, with the same input, to retry a timeout without a second charge.
  `maxChargeUsd` caps the debit; the API refuses a higher charge before any
  debit.
- The stated error is the agreement of your picked points (RMS and maximum, in
  metres), not survey or house accuracy. A response that does not match what was
  sent throws `FloorMergeResponseError`; keep the original scans.

## Changes

- Paid Vastu pricing models carry the price only: read `price`, `computedPriceUsd` or `settledChargeUsd`. In earlier releases, reading one of the removed pricing accessors now crashes, because the API no longer sends it.

## Keys

**Never ship a key inside an app you distribute.** Anything in a shipped binary or a
web page is readable by anyone who has it, and calls are billed to that key's account.
Route requests through a server you control and keep the key there.

The client refuses to help you do otherwise: the base URL must be HTTPS or a real
loopback address, and it does not follow cross-origin redirects with credentials
attached.

## Tests

```sh
swift test
```

The suite runs against frozen responses captured from the API, plus a bundled
dependency-free loopback HTTP server, so it needs no network access and no API key.

## License

MIT — see `LICENSE`.
