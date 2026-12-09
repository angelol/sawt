import XCTest
@testable import SawtCore

final class ServerEventTests: XCTestCase {
    func parse(_ json: String) -> ServerEvent? { ServerEvent.parse(json.data(using: .utf8)!) }

    func testDelta() {
        XCTAssertEqual(parse(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"i1","delta":"Hey"}"#),
                       .delta(itemId: "i1", text: "Hey"))
    }

    func testCompleted() {
        XCTAssertEqual(parse(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"i1","transcript":"Hey there."}"#),
                       .completed(itemId: "i1", transcript: "Hey there."))
    }

    func testCommitted() {
        XCTAssertEqual(parse(#"{"type":"input_audio_buffer.committed","item_id":"i2","previous_item_id":null}"#),
                       .committed(itemId: "i2", previousItemId: nil))
    }

    func testErrorCarriesClientEventId() {
        let json = #"{"type":"error","error":{"type":"invalid_request_error","code":"x","message":"too long","event_id":"sawt_session_3"}}"#
        XCTAssertEqual(parse(json), .error(type: "invalid_request_error", code: "x", message: "too long", clientEventId: "sawt_session_3"))
    }

    func testUnknownType() {
        XCTAssertEqual(parse(#"{"type":"conversation.item.created"}"#), .other(type: "conversation.item.created"))
    }

    func testSessionUpdateEvent() throws {
        let config = TranscriptionConfig(prompt: "ctx", languages: ["en"], delay: "low", noiseReduction: "far_field")
        let event = config.sessionUpdateEvent(eventId: "e1")
        let data = try JSONSerialization.data(withJSONObject: event)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let session = try XCTUnwrap(obj["session"] as? [String: Any])
        XCTAssertEqual(session["type"] as? String, "transcription")
        let input = try XCTUnwrap((session["audio"] as? [String: Any])?["input"] as? [String: Any])
        XCTAssertTrue(input["turn_detection"] is NSNull)
        let t = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(t["model"] as? String, "gpt-live-transcribe")
        XCTAssertEqual(t["prompt"] as? String, "ctx")
        XCTAssertEqual(t["languages"] as? [String], ["en"])
        XCTAssertEqual(t["delay"] as? String, "low")
        XCTAssertEqual((input["noise_reduction"] as? [String: Any])?["type"] as? String, "far_field")
    }
}
