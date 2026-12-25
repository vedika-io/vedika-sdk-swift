# Changelog

## 1.8.0

### Added

- Files with a question (`attachments`), and what your app can show beside the
  answer (`show`), with `speed: "pro-ultra"`.
- Your own tools (`tools`, `toolTurnId`, `toolResults`), with `toolChoice`, the
  model API's own tool types (`VedikaTool(type:name:extra:)`) and other tool keys
  in `extra`.
- The computer and browser toolsets (`VedikaTool(type:)`, no name), and
  `toolsetName` on a `VedikaToolCall`.
- `maxTokens`, `effort`, `detail`, `stop` and your own `idempotencyKey` on a
  question, and a PDF by link (`VedikaFile(url:title:)`).
- `systemPrompt`, `promptSystem`, `responseFormat`, `responseSchema`,
  `thinkingSummary`, `vastuContext`, `webSearch` and `memoryUserId` on a
  question.
- `VedikaAnswer` carries `toolCalls`, `charts`, `cards`, `webSearch`,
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
