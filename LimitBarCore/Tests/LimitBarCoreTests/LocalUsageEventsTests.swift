import Foundation
import Testing
@testable import LimitBarCore

@Suite("Codex usage events")
struct CodexUsageEventsTests {
    private func line(_ stamp: String, total: (Int, Int), last: (Int, Int)) -> String {
        """
        {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(total.0),"output_tokens":\(total.1)},"last_token_usage":{"input_tokens":\(last.0),"output_tokens":\(last.1)}}}}
        """
    }

    private let context = #"{"timestamp":"2026-11-02T09:00:00.000Z","type":"turn_context","payload":{"model":"gpt-test"}}"#

    @Test("each request is billed once: repeated ticks and zero markers are ignored")
    func requestsBilledOnce() {
        let text = [
            context,
            line("2026-11-02T09:00:01.000Z", total: (30, 10), last: (30, 10)),
            line("2026-11-02T09:00:02.000Z", total: (30, 10), last: (30, 10)),
            line("2026-11-02T09:00:03.000Z", total: (130, 60), last: (100, 50)),
            line("2026-11-02T09:00:04.000Z", total: (130, 60), last: (0, 0))
        ].joined(separator: "\n")
        let events = CodexUsageEventParser.events(from: Data(text.utf8))
        #expect(events.map(\.inputTokens) == [30, 100])
        #expect(events.map(\.outputTokens) == [10, 50])
        #expect(events.allSatisfy { $0.model == "gpt-test" })
    }

    @Test("history copied by a forked session is not counted again")
    func forkCopiesIgnored() {
        let meta = #"{"timestamp":"2026-11-02T09:00:00.000Z","type":"session_meta","payload":{"id":"a","forked_from_id":"b"}}"#
        let text = [
            meta, context,
            line("2026-11-02T09:00:00.100Z", total: (5_000, 400), last: (200, 20)),
            line("2026-11-02T09:00:00.200Z", total: (5_200, 420), last: (200, 20)),
            line("2026-11-02T09:00:10.000Z", total: (5_300, 450), last: (100, 30))
        ].joined(separator: "\n")
        let events = CodexUsageEventParser.events(from: Data(text.utf8))
        #expect(events.map(\.inputTokens) == [100])
        #expect(events.map(\.outputTokens) == [30])
    }

    @Test("a restarted counter bills the new request, and events without a model are skipped")
    func restartedCounters() {
        let text = [
            line("2026-11-02T08:59:00.000Z", total: (10, 1), last: (10, 1)),
            context,
            line("2026-11-02T09:00:01.000Z", total: (100, 10), last: (100, 10)),
            line("2026-11-02T09:05:00.000Z", total: (40, 4), last: (40, 4))
        ].joined(separator: "\n")
        let events = CodexUsageEventParser.events(from: Data(text.utf8))
        #expect(events.map(\.inputTokens) == [100, 40])
    }

    @Test("CODEX_HOME overrides the default folder and ~ expands to the home directory")
    func codexHome() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(LimitBarFileLocations.codexSessionsDirectory(homeDirectory: home).path == "/Users/someone/.codex/sessions")
        #expect(LimitBarFileLocations.codexSessionsDirectory(homeDirectory: home, environment: ["CODEX_HOME": "/data/codex"]).path == "/data/codex/sessions")
        #expect(LimitBarFileLocations.codexSessionsDirectory(homeDirectory: home, environment: ["CODEX_HOME": "~/alt"]).path == "/Users/someone/alt/sessions")
        #expect(LimitBarFileLocations.codexSessionsDirectory(homeDirectory: home, environment: ["CODEX_HOME": "  "]).path == "/Users/someone/.codex/sessions")
    }

    @Test("exporter writes importable events for recent files only")
    func exporter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-export-\(UUID().uuidString)")
        let sessions = root.appendingPathComponent("sessions/2026/11/02")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        try [context, line(stamp, total: (10, 2), last: (10, 2))].joined(separator: "\n").write(to: sessions.appendingPathComponent("rollout-a.jsonl"), atomically: true, encoding: .utf8)
        let output = root.appendingPathComponent("out/codex-usage-events.jsonl")
        let exporter = LocalUsageEventExporter.codex()
        let wrote = await exporter.export(sessionsDirectory: root.appendingPathComponent("sessions"), to: output, now: now)
        #expect(wrote)
        let text = try String(contentsOf: output, encoding: .utf8)
        #expect(text.contains("\"inputTokens\":10"))
        #expect(text.contains("\"outputTokens\":2"))
    }
}

@Suite("Claude Code usage events")
struct ClaudeUsageEventsTests {
    private func assistant(_ id: String, _ request: String, model: String = "claude-test", input: Int, output: Int, cacheRead: Int = 0) -> String {
        """
        {"type":"assistant","timestamp":"2026-11-02T09:00:00.000Z","requestId":"\(request)","message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_read_input_tokens":\(cacheRead),"cache_creation_input_tokens":0}}}
        """
    }

    @Test("input includes cached reads and synthetic or empty messages are skipped")
    func inputIncludesCache() {
        let text = [
            assistant("m1", "r1", input: 10, output: 5, cacheRead: 90),
            assistant("m2", "r2", model: "<synthetic>", input: 1, output: 1),
            #"{"type":"user","message":{"usage":{"input_tokens":5}}}"#
        ].joined(separator: "\n")
        let events = ClaudeUsageEventParser.events(from: Data(text.utf8))
        #expect(events.map(\.inputTokens) == [100])
        #expect(events.map(\.outputTokens) == [5])
    }

    @Test("the same message in several content-block lines or files counts once")
    func duplicatesCountOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-export-\(UUID().uuidString)")
        let projects = root.appendingPathComponent("projects/p")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        let line = assistant("m1", "r1", input: 10, output: 5).replacingOccurrences(of: "2026-11-02T09:00:00.000Z", with: stamp)
        try [line, line].joined(separator: "\n").write(to: projects.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try line.write(to: projects.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        let exporter = LocalUsageEventExporter.claudeCode()
        let output = root.appendingPathComponent("out.jsonl")
        #expect(await exporter.export(sessionsDirectory: root.appendingPathComponent("projects"), to: output))
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 1)
    }

    @Test("CLAUDE_CONFIG_DIR overrides the default projects folder")
    func claudeConfigDir() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(LimitBarFileLocations.claudeProjectsDirectory(homeDirectory: home).path == "/Users/someone/.claude/projects")
        #expect(LimitBarFileLocations.claudeProjectsDirectory(homeDirectory: home, environment: ["CLAUDE_CONFIG_DIR": "/data/c"]).path == "/data/c/projects")
        #expect(LimitBarFileLocations.claudeProjectsDirectory(homeDirectory: home, environment: ["CLAUDE_CONFIG_DIR": "~/alt"]).path == "/Users/someone/alt/projects")
    }
}

@Suite("Session line scanner")
struct SessionLineScannerTests {
    private func lines(_ text: String, markers: [String]) -> [String] {
        var found: [String] = []
        SessionLineScanner.forEachLine(in: Data(text.utf8), containingAny: markers.map { Data($0.utf8) }) {
            found.append(String(decoding: $0, as: UTF8.self))
        }
        return found
    }

    @Test("only lines holding a marker are returned, in file order")
    func keepsMarkedLines() {
        #expect(lines("a usage 1\nnothing here\nb usage 2\n", markers: ["usage"]) == ["a usage 1", "b usage 2"])
    }

    @Test("the last line counts without a trailing newline, and blank lines are skipped")
    func handlesFileEnds() {
        #expect(lines("\n\nusage one\n\nusage two", markers: ["usage"]) == ["usage one", "usage two"])
        #expect(lines("", markers: ["usage"]).isEmpty)
        #expect(lines("\n", markers: ["usage"]).isEmpty)
    }

    @Test("any one of several markers is enough")
    func matchesAnyMarker() {
        #expect(lines("token_count x\nturn_context y\nother\n", markers: ["session_meta", "turn_context", "token_count"]) == ["token_count x", "turn_context y"])
    }

    @Test("a marker split across two lines does not match")
    func markerDoesNotCrossLines() {
        #expect(lines("us\nage\n", markers: ["usage"]).isEmpty)
    }

    @Test("Claude usage still parses from a file with unrelated lines, blank lines and no final newline")
    func claudeParserReadsMixedFile() {
        let record = #"{"type":"assistant","timestamp":"2026-11-02T09:00:00.000Z","requestId":"r1","message":{"id":"m1","model":"claude-test","usage":{"input_tokens":10,"output_tokens":5}}}"#
        let text = [#"{"type":"user","message":"hello"}"#, "", record].joined(separator: "\n")
        let events = ClaudeUsageEventParser.events(from: Data(text.utf8))
        #expect(events.map(\.inputTokens) == [10])
        #expect(events.map(\.outputTokens) == [5])
    }
}

@Suite("Append-only session export")
struct AppendOnlyExportTests {
    private final class ParsedSizes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int] = []
        func add(_ size: Int) { lock.lock(); values.append(size); lock.unlock() }
        var all: [Int] { lock.lock(); defer { lock.unlock() }; return values }
    }

    private func record(_ id: Int, input: Int = 10) -> String {
        #"{"type":"assistant","timestamp":"2026-11-02T09:00:00.000Z","requestId":"r\#(id)","message":{"id":"m\#(id)","model":"claude-test","usage":{"input_tokens":\#(input),"output_tokens":1}}}"#
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("append-only-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, to url: URL, second: Int) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_790_000_000 + Double(second))], ofItemAtPath: url.path)
    }

    private func totalInput(_ exporter: LocalUsageEventExporter) async -> Int {
        await exporter.dailyUsage().reduce(0) { $0 + $1.inputTokens }
    }

    private let now = Date(timeIntervalSince1970: 1_790_000_100)

    @Test("a grown file is read from where it stopped, not from the top")
    func readsOnlyAppendedLines() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sessions/a.jsonl")
        let output = folder.appendingPathComponent("out.jsonl")
        let sizes = ParsedSizes()
        let exporter = LocalUsageEventExporter(appendOnly: true) { data in sizes.add(data.count); return ClaudeUsageEventParser.events(from: data) }

        let first = record(1) + "\n" + record(2) + "\n"
        try write(first, to: file, second: 0)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 20)

        let added = record(3) + "\n"
        try write(first + added, to: file, second: 1)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 30)
        // After the first full read (finished lines, then an empty tail), only the new line is parsed.
        #expect(sizes.all.suffix(1) == [added.utf8.count])
    }

    @Test("a last line without a newline is counted once, and not again when its newline arrives")
    func tailLineIsNotCountedTwice() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sessions/a.jsonl")
        let output = folder.appendingPathComponent("out.jsonl")
        let exporter = LocalUsageEventExporter(appendOnly: true, parse: ClaudeUsageEventParser.events(from:))

        try write(record(1) + "\n" + record(2), to: file, second: 0)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 20)

        try write(record(1) + "\n" + record(2) + "\n", to: file, second: 1)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 20)

        try write(record(1) + "\n" + record(2) + "\n" + record(3), to: file, second: 2)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 30)
    }

    @Test("a file that was rewritten, not appended, is read again from the top")
    func rewrittenFileIsReparsed() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sessions/a.jsonl")
        let output = folder.appendingPathComponent("out.jsonl")
        let exporter = LocalUsageEventExporter(appendOnly: true, parse: ClaudeUsageEventParser.events(from:))

        try write(record(1, input: 10) + "\n" + record(2, input: 10) + "\n", to: file, second: 0)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 20)

        try write(record(7, input: 99) + "\n" + record(8, input: 99) + "\n" + record(9, input: 99) + "\n", to: file, second: 1)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(await totalInput(exporter) == 297)
    }

    @Test("files that are not append-only are always parsed whole")
    func wholeFileWhenNotAppendOnly() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sessions/a.jsonl")
        let output = folder.appendingPathComponent("out.jsonl")
        let sizes = ParsedSizes()
        let exporter = LocalUsageEventExporter { data in sizes.add(data.count); return ClaudeUsageEventParser.events(from: data) }

        let first = record(1) + "\n"
        try write(first, to: file, second: 0)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        try write(first + record(2) + "\n", to: file, second: 1)
        await exporter.export(sessionsDirectory: folder.appendingPathComponent("sessions"), to: output, now: now)
        #expect(sizes.all == [first.utf8.count, first.utf8.count + record(2).utf8.count + 1])
    }
}

@Suite("Fast ISO 8601 timestamps")
struct FastISO8601Tests {
    private func formatterDate(_ text: String) -> Date? {
        SharedISO8601.fractional.date(from: text) ?? SharedISO8601.plain.date(from: text)
    }

    @Test("matches the formatter exactly for whole-second and millisecond timestamps")
    func matchesFormatter() {
        let samples = [
            "1970-01-01T00:00:00Z", "2026-11-02T09:00:01.000Z", "2026-11-02T09:00:01.123Z", "2024-02-29T23:59:59.999Z",
            "2000-02-29T12:00:00Z", "1999-12-31T23:59:59Z", "2038-01-19T03:14:08.500Z", "2026-12-08T10:08:55Z"
        ]
        for text in samples {
            #expect(FastISO8601.date(from: text) == formatterDate(text), "\(text)")
            #expect(FastISO8601.date(from: text) != nil, "\(text)")
        }
    }

    @Test("a sweep of dates agrees with the formatter to the last bit")
    func sweepAgrees() {
        var seconds = 1_500_000_000.0
        while seconds < 1_900_000_000 {
            let whole = Date(timeIntervalSince1970: seconds)
            let text = SharedISO8601.plain.string(from: whole)
            #expect(FastISO8601.date(from: text) == formatterDate(text), "\(text)")
            let withMilliseconds = String(text.dropLast()) + ".417Z"
            #expect(FastISO8601.date(from: withMilliseconds) == formatterDate(withMilliseconds), "\(withMilliseconds)")
            seconds += 1_234_567
        }
    }

    @Test("other shapes and impossible dates return nil so the formatter can decide")
    func rejectsOtherShapes() {
        for text in ["", "2026-11-02", "2026-11-02T09:00:01+01:00", "2026-11-02T09:00:01.12Z", "2026-11-02T09:00:01.123456Z",
                     "2026-02-30T09:00:01Z", "2026-13-02T09:00:01Z", "2026-11-02T24:00:01Z", "2026-11-02 09:00:01Z", "2026-11-02T09:00:0xZ"] {
            #expect(FastISO8601.date(from: text) == nil, "\(text)")
        }
    }

    @Test("the public parsers still read offsets through the formatter")
    func fallbackStillWorks() {
        #expect(parseUsageTimestamp("2026-11-02T10:00:01+01:00") == parseUsageTimestamp("2026-11-02T09:00:01Z"))
        #expect(CollectorSchemaV1.parseTimestamp("2026-11-02T10:00:01.250+01:00") == CollectorSchemaV1.parseTimestamp("2026-11-02T09:00:01.250Z"))
    }
}
