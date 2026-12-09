import Foundation

/// Transcription settings sent with `session.update` (REQUIREMENTS R4, R5).
public struct TranscriptionConfig: Equatable, Sendable {
    public var model: String
    public var prompt: String?
    public var keywords: [String]?
    public var languages: [String]?
    /// minimal | low | medium | high | xhigh. nil leaves the server default.
    public var delay: String?
    /// near_field | far_field. nil turns noise reduction off.
    public var noiseReduction: String?

    public init(model: String = "gpt-live-transcribe",
                prompt: String? = nil,
                keywords: [String]? = nil,
                languages: [String]? = nil,
                delay: String? = nil,
                noiseReduction: String? = nil) {
        self.model = model
        self.prompt = prompt
        self.keywords = keywords
        self.languages = languages
        self.delay = delay
        self.noiseReduction = noiseReduction
    }

    /// The `session.update` client event for this configuration.
    public func sessionUpdateEvent(eventId: String) -> [String: Any] {
        var transcription: [String: Any] = ["model": model]
        if let prompt, !prompt.isEmpty { transcription["prompt"] = prompt }
        if let keywords, !keywords.isEmpty { transcription["keywords"] = keywords }
        if let languages, !languages.isEmpty { transcription["languages"] = languages }
        if let delay { transcription["delay"] = delay }

        let input: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": AudioFormat.sampleRate],
            "transcription": transcription,
            "turn_detection": NSNull(),
            "noise_reduction": noiseReduction.map { ["type": $0] as Any } ?? NSNull(),
        ]
        return [
            "type": "session.update",
            "event_id": eventId,
            "session": [
                "type": "transcription",
                "audio": ["input": input],
            ] as [String: Any],
        ]
    }
}

/// Audio format sent to the API: mono PCM16 little-endian at 24 kHz (R5.1).
public enum AudioFormat {
    public static let sampleRate = 24_000
    public static let bytesPerSample = 2
    public static func bytes(forMilliseconds ms: Int) -> Int {
        sampleRate * ms / 1000 * bytesPerSample
    }
}
