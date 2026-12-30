# Changelog

## Unreleased

## 1.9.0 - 2026-12-30

### Changed

- `VedikaAnswerFile` is now a finished file the model wrote with code: `id`, `title`, `mimeType` and `sizeBytes`. `columns`, `rows` and `text` are gone, and `show` needs no `"file"`. `finalAnswer()` collects a stream's `file` events, and `downloadFile` takes the `id`.

### Added

- `ask` and `streamQuestion` take `container` (skills), sent as you write it, and `downloadFile` returns the bytes of a file an answer made.
- The 26 Vastu calls that judge a home take `plan`: the home as an earlier call returned it, in place of its rooms and outline. `vastuJobSubmit` sends each flat type of a building once, as `plans`, and each flat says how it stands.
- A room of a plan takes `fittings`: which way the bed, the cook, the toilet seat, the person at prayer and the desk face. The answer says in `fittings` what to keep and what to turn.
- `askVastuReport` takes the home itself: `plan`, as a Vastu call returned it, or `propertyId`, a home you saved. It is checked before the answer, so your app makes no call of its own first.
- Vastu answers that name a fault carry `remedySteps`: what to do today, how to arrange the room, what custom adds, what an owner and a tenant can do, and when to leave it as it is. The same fault gets the same steps from every call.
- Palm reading, on `client.palmistry`: `read` (one hand or both, with `deep`, `question`,
  `birth` and `tracedPhoto`), `ask`, `reportPDF`, `compatibility`, `withChart` and
  `deleteReading`. `VedikaApiError.palmDisplay` says why a photo could not be read and how
  to take a better one.

## 1.8.0

### Added

- Files with a question (`attachments`), and what your app can show beside the
  answer (`show`).
- Your own tools (`tools`, `toolTurnId`, `toolResults`), with `toolChoice`, the
  model API's own tool types (`VedikaTool(type:name:extra:)`) and other tool keys
  in `extra`.
- The computer and browser toolsets (`VedikaTool(type:)`, no name), and
  `toolsetName` on a `VedikaToolCall`.
- `maxTokens`, `effort`, `model`, `thinking`, `detail`, `stop` and your own `idempotencyKey` on a
  question, and a PDF by link (`VedikaFile(url:title:)`).
- `systemPrompt`, `promptSystem`, `responseFormat`, `responseSchema`,
  `thinkingSummary`, `vastuContext`, `webSearch` and `memoryUserId` on a
  question.
- `VedikaAnswer` carries `toolCalls`, `charts`, `cards`, `webSearch` (with every page the searches returned in `results`),
  `limitedReason` and `thinkingSummary`, and `VedikaAnswer(response:)` reads the
  reply of `ask` into it.
- `getMemory`, `replaceMemory`, `deleteMemory` and `deleteConversation`.

### Changed

- A request may take 120 seconds when you set no `timeout`, no longer 30: an
  answer that reads a file or searches the web can take a minute.
- The stream events `chart`, `card`, `web_search`, `tool_use`, `answer_limited`
  and `thinking_summary` now have their own `kind` instead of `unknown`. A
  `switch` over `VedikaStreamEvent.Kind` without `default` needs the new cases.
- `show: ["file"]`, `VedikaAnswer.files` and the `file` stream event carry the
  content of a file the person asked for. The `tool_use_delta` stream event
  carries your tool's input as it is written. Both have their own `kind`
  (`file`, `toolUseDelta`).
