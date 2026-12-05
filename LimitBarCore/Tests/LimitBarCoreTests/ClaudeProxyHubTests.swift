import Foundation
import Testing
@testable import LimitBarCore

@Suite("Claude proxy hub")
struct ClaudeProxyHubTests {
    private func file(email: String, disabled: Bool = false, signals: String = "{}") -> String {
        #"{"provider":"claude","email":"\#(email)","label":"x","disabled":\#(disabled),"quota":{"observed_at":"2026-12-05T10:00:00Z","signals":\#(signals)}}"#
    }

    private let signals = #"{"Anthropic-Ratelimit-Unified-5h-Utilization":"0.02","Anthropic-Ratelimit-Unified-5h-Reset":"1800000000","Anthropic-Ratelimit-Unified-7d-Utilization":"0.99","Anthropic-Ratelimit-Unified-7d-Reset":"1800500000"}"#

    @Test("two accounts map to 5-hour and 7-day windows as percentages")
    func twoAccounts() throws {
        let json = #"{"files":["# + file(email: "a@example.test", signals: signals) + "," + file(email: "b@example.test", signals: signals) + "]}"
        let accounts = try #require(ClaudeProxyHub.parse(Data(json.utf8)))
        #expect(accounts.map(\.email) == ["a@example.test", "b@example.test"])
        let windows = accounts[0].windows
        #expect(windows.map(\.label) == ["Session (5 hours)", "Weekly"])
        #expect(abs(windows[0].usedPercent - 2) < 0.0001)
        #expect(abs(windows[1].usedPercent - 99) < 0.0001)
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(accounts[0].observedAt != nil)
    }

    @Test("empty signals mean no data, not zero")
    func emptySignals() throws {
        let json = #"{"files":["# + file(email: "a@example.test") + #","# + #"{"provider":"claude","email":"c@example.test"}"# + "]}"
        let accounts = try #require(ClaudeProxyHub.parse(Data(json.utf8)))
        #expect(accounts.count == 2)
        #expect(accounts.allSatisfy { !$0.hasUsageData && $0.windows.isEmpty })
    }

    @Test("disabled flag is kept and non-Claude files are skipped")
    func disabledAndOtherProviders() throws {
        let json = #"{"files":["# + file(email: "a@example.test", disabled: true, signals: signals) + #","# + #"{"provider":"codex","email":"o@example.test"}"# + "]}"
        let accounts = try #require(ClaudeProxyHub.parse(Data(json.utf8)))
        #expect(accounts.count == 1)
        #expect(accounts[0].isDisabled)
    }

    @Test("malformed JSON returns nil and fetch reports a safe failure")
    func malformed() async {
        #expect(ClaudeProxyHub.parse(Data("not json".utf8)) == nil)
        #expect(ClaudeProxyHub.parse(Data(#"{"files":"nope"}"#.utf8)) == nil)
        let state = await ClaudeProxyHub.fetch(configuration, client: StubHubClient(.response(200, "not json")))
        guard case .failed = state else { Issue.record("expected failed, got \(state)"); return }
    }

    private var configuration: ClaudeHubConfiguration {
        ClaudeHubConfiguration(baseURL: URL(string: "http://127.0.0.1:8317")!, managementKey: "fake-key-for-tests")
    }

    @Test("401 and 403 are auth failures; the gate blocks retries until the key changes", arguments: [401, 403])
    func authFailure(status: Int) async {
        let state = await ClaudeProxyHub.fetch(configuration, client: StubHubClient(.response(status, "")))
        #expect(state == .authFailed(statusCode: status))
        var gate = ClaudeHubAuthGate()
        #expect(gate.allows(configuration))
        gate.record(state, for: configuration)
        #expect(!gate.allows(configuration))
        let changed = ClaudeHubConfiguration(baseURL: configuration.baseURL, managementKey: "another-fake-key")
        #expect(gate.allows(changed))
    }

    @Test("unreachable hub and success send the bearer key to the management path")
    func requestAndUnreachable() async throws {
        let down = await ClaudeProxyHub.fetch(configuration, client: StubHubClient(.failure))
        #expect(down == .unreachable)
        let stub = StubHubClient(.response(200, #"{"files":[]}"#))
        let state = await ClaudeProxyHub.fetch(configuration, client: stub)
        guard case let .loaded(accounts, _) = state else { Issue.record("expected loaded"); return }
        #expect(accounts.isEmpty)
        let request = try #require(stub.last)
        #expect(request.url.path == "/v0/management/auth-files")
        #expect(request.headers["Authorization"] == "Bearer fake-key-for-tests")
    }

    @Test("configuration never prints the key")
    func redaction() {
        #expect(!String(describing: configuration).contains("fake-key-for-tests"))
        #expect(!String(reflecting: configuration).contains("fake-key-for-tests"))
        #expect(!configuration.fingerprint.contains("fake-key-for-tests"))
        #expect(ClaudeHubState.authFailed(statusCode: 403).message?.contains("403") == true)
        #expect(ClaudeHubState.notConfigured.message?.contains("Settings") == true)
    }
}

private final class StubHubClient: HTTPClient, @unchecked Sendable {
    enum Outcome { case response(Int, String), failure }
    private let outcome: Outcome
    private let lock = NSLock()
    private var requests: [HTTPRequest] = []
    var last: HTTPRequest? { lock.withLock { requests.last } }
    init(_ outcome: Outcome) { self.outcome = outcome }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { requests.append(request) }
        switch outcome {
        case let .response(status, body): return HTTPResponse(statusCode: status, data: Data(body.utf8))
        case .failure: throw URLError(.cannotConnectToHost)
        }
    }
}
