// Harness for the Realtime transcription API (gpt-live-transcribe).
//
// Streams speech synthesized with macOS `say` to a transcription session at
// real-time speed, commits at the gaps between segments, and logs every server
// event. Used to learn protocol behaviour the docs don't state. See --help.

import Foundation
import SawtCore

let usage = """
Usage:
  realtime-harness turns [options] --say "text" [--say "text" ...]
  realtime-harness prompt-limit [--env PATH]

turns options:
  --say TEXT          a speech segment (repeat for several segments)
  --gap-ms N          silence between segments (default 1200)
  --single-turn       commit once at the end instead of at every gap
  --silence-turn      append a turn of 2 s silence only, then commit it
  --prompt TEXT       transcription prompt
  --delay LEVEL       minimal|low|medium|high|xhigh (default: not sent)
  --noise TYPE        near_field|far_field (default: off)
  --label NAME        name of the log file (default: timestamp)
  --split-at-silence N  split segments at internal pauses of at least N ms and
                      commit at each (use [[slnc 1000]] in --say text for a pause)
  --repeat N          repeat all segments N times (for long-dictation tests)
  --tail-ms N         silence before the final commit (default 300; the app sends none)
  --truncate-ms N     cut all speech to its first N ms (very short key press)
  --context-file PATH text standing in for OCR output of the screen
  --context-as WHAT   prompt|keywords|both: how the context is sent (default keywords)
  --app NAME          name of the app being dictated into (opens the prompt)

common:
  --env PATH          .env file with OPENAI_API_KEY (default: ./.env)
  --out DIR           directory for raw event logs (default: ./harness-logs)

The API key is read from the OPENAI_API_KEY environment variable or the .env file.
It is never printed.
"""

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first, ["turns", "prompt-limit", "keywords-limit"].contains(mode) else {
    print(usage); exit(args.first == "--help" || args.first == "-h" ? 0 : 1)
}
args.removeFirst()

var segments: [String] = []
var gapMs = 1200
var singleTurn = false
var silenceTurn = false
var prompt: String?
var delay: String?
var noise: String?
var label: String?
var splitAtSilenceMs: Int?
var repeatCount = 1
var tailMs = 300
var truncateMs: Int?
var contextFile: String?
var contextAs = "keywords"
var appName: String?
var envPath = ".env"
var outDir = "harness-logs"

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write("error: \(msg)\n".data(using: .utf8)!)
    exit(1)
}

var it = args.makeIterator()
func value(_ name: String) -> String {
    guard let v = it.next() else { fail("missing value for \(name)") }
    return v
}
while let a = it.next() {
    switch a {
    case "--say": segments.append(value(a))
    case "--gap-ms": gapMs = Int(value(a)) ?? gapMs
    case "--single-turn": singleTurn = true
    case "--silence-turn": silenceTurn = true
    case "--prompt": prompt = value(a)
    case "--delay": delay = value(a)
    case "--noise": noise = value(a)
    case "--label": label = value(a)
    case "--split-at-silence": splitAtSilenceMs = Int(value(a))
    case "--repeat": repeatCount = max(1, Int(value(a)) ?? 1)
    case "--tail-ms": tailMs = Int(value(a)) ?? tailMs
    case "--truncate-ms": truncateMs = Int(value(a))
    case "--context-file": contextFile = value(a)
    case "--context-as": contextAs = value(a)
    case "--app": appName = value(a)
    case "--env": envPath = value(a)
    case "--out": outDir = value(a)
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown option \(a)")
    }
}

// MARK: - API key

func loadAPIKey() -> String {
    if let k = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !k.isEmpty { return k }
    guard let text = try? String(contentsOfFile: envPath, encoding: .utf8) else {
        fail("OPENAI_API_KEY not set and \(envPath) not readable")
    }
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: "=", maxSplits: 1)
        if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "OPENAI_API_KEY" {
            return parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
    }
    fail("OPENAI_API_KEY not found in \(envPath)")
}

let apiKey = loadAPIKey()

// MARK: - Logging

let start = Date()
func t() -> String { String(format: "%7.3f", Date().timeIntervalSince(start)) }
func log(_ msg: String) { print("[\(t())] \(msg)"); fflush(stdout) }

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let stamp = ISO8601DateFormatter().string(from: start).replacingOccurrences(of: ":", with: "-")
let logPath = "\(outDir)/\(mode)-\(label ?? stamp).jsonl"
FileManager.default.createFile(atPath: logPath, contents: nil)
let rawLog = FileHandle(forWritingAtPath: logPath)!

func logRaw(_ kind: String, _ data: Data) {
    // One JSON object per line: {"t": seconds, "dir": "in"|"out", "event": {...}}
    guard let obj = try? JSONSerialization.jsonObject(with: data) else { return }
    let line: [String: Any] = ["t": Date().timeIntervalSince(start), "dir": kind, "event": obj]
    if let d = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
        rawLog.write(d); rawLog.write("\n".data(using: .utf8)!)
    }
}

// MARK: - Speech synthesis

func synthesize(_ text: String) -> Data {
    let path = NSTemporaryDirectory() + "sawt-harness-\(UUID().uuidString).wav"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-o", path, "--data-format=LEI16@\(AudioFormat.sampleRate)", text]
    do { try p.run() } catch { fail("could not run say: \(error)") }
    p.waitUntilExit()
    guard p.terminationStatus == 0, let wav = FileManager.default.contents(atPath: path) else {
        fail("say failed for: \(text)")
    }
    try? FileManager.default.removeItem(atPath: path)
    return pcmData(fromWAV: wav)
}

/// Extracts the samples of the "data" chunk from a RIFF/WAVE file.
func pcmData(fromWAV wav: Data) -> Data {
    let bytes = [UInt8](wav)
    var i = 12
    while i + 8 <= bytes.count {
        let id = String(bytes: bytes[i..<i + 4], encoding: .ascii) ?? ""
        let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
        if id == "data" { return Data(bytes[(i + 8)..<min(i + 8 + size, bytes.count)]) }
        i += 8 + size + (size % 2)
    }
    fail("no data chunk in WAV")
}

func silence(ms: Int) -> Data { Data(count: AudioFormat.bytes(forMilliseconds: ms)) }

/// Splits PCM16 audio at runs of near-silence of at least `minMs`, cutting in the
/// middle of each run.
func splitAtSilence(_ pcm: Data, minMs: Int) -> [Data] {
    let samples: [Int16] = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    let minRun = AudioFormat.sampleRate * minMs / 1000
    var parts: [Data] = []
    var partStart = 0, runStart: Int? = nil
    for (i, s) in samples.enumerated() {
        if abs(Int(s)) < 64 {
            if runStart == nil { runStart = i }
        } else {
            if let r = runStart, i - r >= minRun, r > partStart {
                let cut = (r + i) / 2
                parts.append(pcm.subdata(in: (partStart * 2)..<(cut * 2)))
                partStart = cut
            }
            runStart = nil
        }
    }
    parts.append(pcm.subdata(in: (partStart * 2)..<pcm.count))
    return parts
}

// MARK: - Client wrapper

let eventQueue = DispatchQueue(label: "events")
let client = RealtimeClient(apiKey: apiKey, callbackQueue: eventQueue)
var eventHandlers: [(ServerEvent) -> Void] = []

func sendLogged(_ event: [String: Any]) {
    var copy = event
    if copy["type"] as? String == "input_audio_buffer.append", let a = copy["audio"] as? String {
        copy["audio"] = "<\(a.count) base64 chars>"
    }
    if let d = try? JSONSerialization.data(withJSONObject: copy) { logRaw("out", d) }
    client.send(event)
}

func connect() {
    let opened = DispatchSemaphore(value: 0)
    client.onOpen = { log("socket open"); opened.signal() }
    client.onClose = { err in log("socket closed\(err.map { ": \($0.localizedDescription)" } ?? "")") }
    client.onEvent = { event, raw in
        logRaw("in", raw)
        for h in eventHandlers { h(event) }
    }
    client.connect()
    if opened.wait(timeout: .now() + 15) == .timedOut { fail("connection did not open within 15 s") }
}

/// Sends session.update and waits for session.updated or a matching error.
/// Returns nil on success, the error message otherwise.
func applySession(_ config: TranscriptionConfig, timeout: Double = 15) -> String? {
    let done = DispatchSemaphore(value: 0)
    var result: String?? = .none
    let id = client.nextEventId("session")
    // Handlers run on eventQueue, so they are added and removed there.
    eventQueue.sync {
        eventHandlers.append { event in
            guard result == nil else { return }
            switch event {
            case .sessionUpdated: result = .some(nil); done.signal()
            case let .error(type, code, message, clientEventId) where clientEventId == id || clientEventId == nil:
                result = .some("\(type)/\(code ?? "-"): \(message)"); done.signal()
            default: break
            }
        }
        sendLogged(config.sessionUpdateEvent(eventId: id))
    }
    let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
    return eventQueue.sync {
        eventHandlers.removeLast()
        if timedOut { return "timeout waiting for session.updated" }
        return result ?? "no result"
    }
}

// MARK: - Mode: turns

func runTurns() {
    guard !segments.isEmpty || silenceTurn else { fail("give at least one --say segment") }

    log("synthesizing \(segments.count) segment(s)")
    var audio = segments.map(synthesize)
    if let splitMs = splitAtSilenceMs {
        // Split segments at internal pauses (e.g. from [[slnc 1000]]) so a commit
        // can land inside one continuous sentence, as client-side VAD would do.
        audio = audio.flatMap { splitAtSilence($0, minMs: splitMs) }
        log("split into \(audio.count) turn(s) at pauses of at least \(splitMs) ms")
        segments = []
    }
    if repeatCount > 1 {
        audio = Array(repeating: audio, count: repeatCount).flatMap { $0 }
        segments = []
    }
    if let truncateMs {
        let limit = AudioFormat.bytes(forMilliseconds: truncateMs)
        audio = [audio.reduce(Data(), +).prefix(limit)].map { Data($0) }
        segments = []
    }
    let totalSeconds = Double(audio.reduce(0) { $0 + $1.count }) / Double(AudioFormat.bytes(forMilliseconds: 1000))
    log(String(format: "speech audio: %.0f s", totalSeconds))

    // Plan: audio and commits in order.
    enum Action { case audio(Data, turn: Int); case commit(turn: Int) }
    var plan: [Action] = []
    var turnCount = 0
    for (i, a) in audio.enumerated() {
        plan.append(.audio(a, turn: turnCount))
        let last = i == audio.count - 1
        if !singleTurn || last {
            plan.append(.audio(silence(ms: last ? tailMs : gapMs / 2), turn: turnCount))
            plan.append(.commit(turn: turnCount))
            turnCount += 1
            if !last { plan.append(.audio(silence(ms: gapMs / 2), turn: turnCount)) }
        } else {
            plan.append(.audio(silence(ms: gapMs), turn: turnCount))
        }
    }
    if silenceTurn {
        plan.append(.audio(silence(ms: 2000), turn: turnCount))
        plan.append(.commit(turn: turnCount))
        turnCount += 1
    }

    // Event tracking.
    struct ItemInfo { var firstSeen = ""; var firstSeenAt = 0.0; var deltas = ""; var deltaCount = 0
                      var firstDeltaAt: Double?; var final: String?; var completedAt: Double?; var failed: String? }
    var items: [String: ItemInfo] = [:]
    var itemOrder: [String] = []
    var committedOrder: [String] = []
    var commitSentAt: [Double] = []
    var turnAudioStart: [Int: Double] = [:]
    let allDone = DispatchSemaphore(value: 0)
    var finishedCount = 0
    let now = { Date().timeIntervalSince(start) }

    func touch(_ id: String, _ kind: String) {
        if items[id] == nil { items[id] = ItemInfo(firstSeen: kind, firstSeenAt: now()); itemOrder.append(id) }
    }

    eventHandlers.append { event in
        switch event {
        case let .committed(id, prev):
            touch(id, "committed"); committedOrder.append(id)
            log("committed item \(id) (previous \(prev ?? "nil"))")
        case let .delta(id, text):
            touch(id, "delta")
            items[id]!.deltas += text; items[id]!.deltaCount += 1
            if items[id]!.firstDeltaAt == nil { items[id]!.firstDeltaAt = now() }
            log("delta   \(id): \(text.debugDescription)")
        case let .completed(id, transcript):
            touch(id, "completed")
            items[id]!.final = transcript; items[id]!.completedAt = now()
            log("FINAL   \(id): \(transcript.debugDescription)")
            finishedCount += 1; if finishedCount == turnCount { allDone.signal() }
        case let .failed(id, message):
            touch(id, "failed"); items[id]!.failed = message
            log("FAILED  \(id): \(message)")
            finishedCount += 1; if finishedCount == turnCount { allDone.signal() }
        case let .error(type, code, message, cid):
            log("ERROR   \(type)/\(code ?? "-") (client event \(cid ?? "-")): \(message)")
        case .other(let type):
            log("event   \(type)")
        case .sessionCreated: log("session.created")
        case .sessionUpdated: log("session.updated")
        }
    }

    let connectStart = now()
    connect()
    var config = TranscriptionConfig(prompt: prompt, delay: delay, noiseReduction: noise)
    if let contextFile {
        guard let text = try? String(contentsOfFile: contextFile, encoding: .utf8) else { fail("cannot read \(contextFile)") }
        let ctx = ScreenContext(ocrText: text, appName: appName)
        if contextAs == "prompt" || contextAs == "both" { config.prompt = ctx.prompt }
        if contextAs == "keywords" || contextAs == "both" { config.keywords = ctx.keywords }
        log("context: prompt \(config.prompt?.count ?? 0) chars, \(config.keywords?.count ?? 0) keywords")
    }
    if let err = applySession(config) { fail("session.update rejected: \(err)") }
    log(String(format: "session ready %.0f ms after connect start", (now() - connectStart) * 1000))

    // Stream at real-time speed in 100 ms chunks.
    let chunk = AudioFormat.bytes(forMilliseconds: 100)
    var clock = Date()
    for action in plan {
        switch action {
        case let .audio(data, turn):
            if turnAudioStart[turn] == nil { turnAudioStart[turn] = now() }
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunk, data.count)
                eventQueue.sync { sendLogged(["type": "input_audio_buffer.append",
                                              "audio": data[offset..<end].base64EncodedString()]) }
                clock = clock.addingTimeInterval(Double(end - offset) / Double(AudioFormat.bytes(forMilliseconds: 1000)))
                let wait = clock.timeIntervalSinceNow
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                offset = end
            }
        case let .commit(turn):
            eventQueue.sync {
                commitSentAt.append(now())
                sendLogged(["type": "input_audio_buffer.commit", "event_id": client.nextEventId("commit")])
            }
            log("commit sent for turn \(turn + 1)")
        }
    }

    if allDone.wait(timeout: .now() + 30) == .timedOut { log("timeout: not all turns finished within 30 s") }
    Thread.sleep(forTimeInterval: 1)  // catch late events
    client.close()

    // Summary.
    eventQueue.sync {
        print("\n=== Summary ===")
        print("item first seen via: " + itemOrder.map { "\($0.suffix(6))=\(items[$0]!.firstSeen)" }.joined(separator: ", "))
        print("committed order:     " + committedOrder.map { String($0.suffix(6)) }.joined(separator: ", "))
        print("first-appearance order matches commit order: \(itemOrder.filter { committedOrder.contains($0) } == committedOrder)")
        for (i, id) in committedOrder.enumerated() {
            let info = items[id]!
            print("\nturn \(i + 1) item \(id)")
            if i < segments.count && !singleTurn { print("  spoken:  \(segments[i].debugDescription)") }
            print("  deltas:  \(info.deltas.debugDescription) (\(info.deltaCount) events)")
            print("  final:   \((info.final ?? info.failed.map { "FAILED: \($0)" } ?? "none").debugDescription)")
            print("  deltas == final: \(info.deltas == info.final)")
            if let fd = info.firstDeltaAt, let s = turnAudioStart[i] {
                print(String(format: "  first delta %.0f ms after turn audio start", (fd - s) * 1000))
            }
            if let c = info.completedAt, i < commitSentAt.count {
                print(String(format: "  final %.0f ms after commit sent", (c - commitSentAt[i]) * 1000))
            }
        }
        print("\nraw events: \(logPath)")
    }
}

// MARK: - Mode: prompt-limit

func runPromptLimit() {
    eventHandlers.append { event in
        if case let .error(type, code, message, cid) = event {
            log("ERROR \(type)/\(code ?? "-") (client event \(cid ?? "-")): \(message)")
        }
    }
    connect()
    // Text resembling OCR output of an app window.
    let sentence = "Project dashboard: Invoice 4711 for Acme GmbH, due 2026-12-31. Owner: Jana Kowalski. Status pending review. "
    func filler(_ n: Int) -> String {
        String(String(repeating: sentence, count: n / sentence.count + 1).prefix(n))
    }
    func accepted(_ n: Int) -> Bool {
        let err = applySession(TranscriptionConfig(prompt: filler(n)))
        log("prompt of \(n) characters: \(err == nil ? "accepted" : "rejected (\(err!))")")
        if !client.isUsable { fail("connection closed after a rejected prompt") }
        return err == nil
    }
    var lo = 100
    guard accepted(lo) else { fail("even a 100-character prompt was rejected") }
    var hi = 1000
    while accepted(hi) {
        lo = hi; hi *= 2
        if hi > 2_000_000 { log("accepted up to \(lo) characters; stopping"); client.close(); return }
    }
    while hi - lo > max(20, lo / 100) {
        let mid = (lo + hi) / 2
        if accepted(mid) { lo = mid } else { hi = mid }
    }
    log("prompt limit: accepted \(lo) characters, rejected \(hi) characters (about \(lo / 4) tokens at 4 characters per token)")
    client.close()
    print("raw events: \(logPath)")
}

// MARK: - Mode: keywords-limit

func runKeywordsLimit() {
    connect()
    func tryKeywords(_ kws: [String]) -> String? {
        let id = client.nextEventId("session")
        var event = TranscriptionConfig().sessionUpdateEvent(eventId: id)
        var session = event["session"] as! [String: Any]
        var audio = session["audio"] as! [String: Any]
        var input = audio["input"] as! [String: Any]
        var transcription = input["transcription"] as! [String: Any]
        transcription["keywords"] = kws
        input["transcription"] = transcription; audio["input"] = input; session["audio"] = audio; event["session"] = session
        let done = DispatchSemaphore(value: 0)
        var result: String?? = .none
        eventQueue.sync {
            eventHandlers.append { ev in
                guard result == nil else { return }
                switch ev {
                case .sessionUpdated: result = .some(nil); done.signal()
                case let .error(_, code, message, cid) where cid == id: result = .some("\(code ?? "-"): \(message)"); done.signal()
                default: break
                }
            }
            sendLogged(event)
        }
        _ = done.wait(timeout: .now() + 15)
        return eventQueue.sync { eventHandlers.removeLast(); return result ?? "timeout" }
    }
    // Count limit with realistic short keywords.
    var n = 10
    while n <= 20_000 {
        let kws = (0..<n).map { "Term\($0)x" }
        let err = tryKeywords(kws)
        log("\(n) keywords (\(kws.joined().count) chars total): \(err == nil ? "accepted" : "rejected: \(err!)")")
        if err != nil { break }
        n *= 2
    }
    // Length limit of one keyword.
    for len in [50, 100, 200, 500, 1000] {
        let err = tryKeywords([String(repeating: "k", count: len)])
        log("one keyword of \(len) chars: \(err == nil ? "accepted" : "rejected: \(err!)")")
        if err != nil { break }
    }
    client.close()
}

switch mode {
case "turns": runTurns()
case "keywords-limit": runKeywordsLimit()
default: runPromptLimit()
}
exit(0)
