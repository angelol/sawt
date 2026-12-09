import Foundation

/// Server events of a Realtime transcription session that sawt acts on.
/// Everything else is reported as `.other` with its type string.
public enum ServerEvent: Equatable, Sendable {
    case sessionCreated
    case sessionUpdated
    /// The audio buffer was committed and will become item `itemId`.
    case committed(itemId: String, previousItemId: String?)
    /// New transcript text for an item; append it to earlier deltas.
    case delta(itemId: String, text: String)
    /// Final transcript of an item.
    case completed(itemId: String, transcript: String)
    case failed(itemId: String, message: String)
    /// `clientEventId` is the `event_id` of the client event that caused the error, if any.
    case error(type: String, code: String?, message: String, clientEventId: String?)
    case other(type: String)

    public static func parse(_ data: Data) -> ServerEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return nil }
        func str(_ key: String, in dict: [String: Any] = obj) -> String? { dict[key] as? String }

        switch type {
        case "session.created":
            return .sessionCreated
        case "session.updated":
            return .sessionUpdated
        case "input_audio_buffer.committed":
            guard let id = str("item_id") else { return nil }
            return .committed(itemId: id, previousItemId: str("previous_item_id"))
        case "conversation.item.input_audio_transcription.delta":
            guard let id = str("item_id") else { return nil }
            return .delta(itemId: id, text: str("delta") ?? "")
        case "conversation.item.input_audio_transcription.completed":
            guard let id = str("item_id") else { return nil }
            return .completed(itemId: id, transcript: str("transcript") ?? "")
        case "conversation.item.input_audio_transcription.failed":
            guard let id = str("item_id") else { return nil }
            let err = obj["error"] as? [String: Any] ?? [:]
            return .failed(itemId: id, message: str("message", in: err) ?? "transcription failed")
        case "error":
            let err = obj["error"] as? [String: Any] ?? [:]
            return .error(type: str("type", in: err) ?? "unknown",
                          code: str("code", in: err),
                          message: str("message", in: err) ?? "",
                          clientEventId: str("event_id", in: err))
        default:
            return .other(type: type)
        }
    }
}
