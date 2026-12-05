import Foundation
import Testing
@testable import LimitBarCore

@Suite("Claude hub local login files")
struct ClaudeHubLocalFilesTests {
    private func loginJSON(email: String, token: String = "tok", type: String = "claude", disabled: Bool = false,
                           expired: String = "2030-01-01T00:00:00Z", tier: String = "default_claude_max_5x") -> String {
        #"{"type":"\#(type)","email":"\#(email)","access_token":"\#(token)","refresh_token":"r","disabled":\#(disabled),"expired":"\#(expired)","rate_limit_tier":"\#(tier)"}"#
    }

    private func tempDirectory(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, body) in files { try Data(body.utf8).write(to: dir.appendingPathComponent(name)) }
        return dir
    }

    @Test("reads Claude logins, skips other providers and non-JSON files, sorts by email")
    func load() throws {
        let dir = try tempDirectory([
            "claude-b.json": loginJSON(email: "b@example.test"),
            "claude-a.json": loginJSON(email: "a@example.test", disabled: true),
            "codex-c.json": loginJSON(email: "c@example.test", type: "codex"),
            "kv.db": "binary",
            "broken.json": "not json",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let logins = ClaudeHubLocalFiles.load(directory: dir)
        #expect(logins.map(\.email) == ["a@example.test", "b@example.test"])
        #expect(logins[0].isDisabled)
        #expect(logins[0].planName == "Max 5x")
        #expect(logins[0].expiresAt == Date(timeIntervalSince1970: 1_893_456_000))
    }

    @Test("a missing hub folder means no hub")
    func missingFolder() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(ClaudeHubLocalFiles.load(directory: dir).isEmpty)
    }

    @Test("plan names come from the rate limit tier")
    func planNames() {
        func plan(_ tier: String?) -> String? {
            ClaudeHubLocalLogin(email: "x", accessToken: "t", isDisabled: false, expiresAt: nil, rateLimitTier: tier).planName
        }
        #expect(plan("default_claude_max_20x") == "Max 20x")
        #expect(plan("default_claude_max") == "Max")
        #expect(plan("default_claude_pro") == "Pro")
        #expect(plan(nil) == nil)
    }

    @Test("the token never appears in descriptions")
    func redaction() {
        let login = ClaudeHubLocalLogin(email: "x", accessToken: "secret-token-value", isDisabled: false, expiresAt: nil, rateLimitTier: nil)
        #expect(!String(describing: login).contains("secret-token-value"))
        #expect(!String(reflecting: login).contains("secret-token-value"))
    }

    @Test("each account gets its own limits; expired and rejected logins get a note, not zero")
    func fetchPerAccount() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let logins = [
            ClaudeHubLocalLogin(email: "a@example.test", accessToken: "tok-a", isDisabled: false, expiresAt: now.addingTimeInterval(3600), rateLimitTier: "default_claude_max_5x"),
            ClaudeHubLocalLogin(email: "b@example.test", accessToken: "tok-b", isDisabled: false, expiresAt: now.addingTimeInterval(-1), rateLimitTier: nil),
            ClaudeHubLocalLogin(email: "c@example.test", accessToken: "tok-c", isDisabled: true, expiresAt: nil, rateLimitTier: nil),
        ]
        let client = StubUsageClient(results: [
            "tok-a": .success(ClaudeRateLimitSnapshot(limits: [
                ClaudeRateLimit(kind: "session", group: .session, percentUsed: 40, severity: .normal, resetsAt: nil, scopeDisplayName: nil, isActive: true),
                ClaudeRateLimit(kind: "weekly_all", group: .weekly, percentUsed: 25, severity: .normal, resetsAt: nil, scopeDisplayName: nil, isActive: false),
            ], fetchedAt: now)),
            "tok-c": .failure(.expiredLogin),
        ])
        let state = await ClaudeHubLocalFiles.fetch(logins: logins, client: client, now: now)
        guard case let .loaded(accounts, _) = state else { Issue.record("expected loaded, got \(state)"); return }
        #expect(accounts.count == 3)
        #expect(accounts[0].windows.map(\.label) == ["Session (5 hours)", "Weekly (all usage)"])
        #expect(accounts[0].windows.map(\.usedPercent) == [40, 25])
        #expect(accounts[0].plan == "Max 5x")
        #expect(accounts[0].note == nil)
        #expect(!accounts[1].hasUsageData && accounts[1].note != nil)
        #expect(!accounts[2].hasUsageData && accounts[2].note != nil && accounts[2].isDisabled)
        // The expired login is never sent to Anthropic.
        #expect(client.requestedTokens == ["tok-a", "tok-c"])
    }
}

private final class StubUsageClient: ClaudeRateLimitsFetching, @unchecked Sendable {
    private let results: [String: Result<ClaudeRateLimitSnapshot, ClaudeRateLimitFailure>]
    private let lock = NSLock()
    private var tokens: [String] = []

    init(results: [String: Result<ClaudeRateLimitSnapshot, ClaudeRateLimitFailure>]) { self.results = results }

    var requestedTokens: [String] { lock.withLock { tokens } }

    func fetchRateLimits(accessToken: String) async -> Result<ClaudeRateLimitSnapshot, ClaudeRateLimitFailure> {
        lock.withLock { tokens.append(accessToken) }
        return results[accessToken] ?? .failure(.requestRejected)
    }
}
