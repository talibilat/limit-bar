import CryptoKit
import Foundation

// Per-account Claude limits from a local CLIProxyAPI hub
// (GET <hub>/v0/management/auth-files). The hub reports the Anthropic unified
// rate-limit headers it last saw for each account, so values only exist after a
// message has passed through that account.

public struct ClaudeHubAccount: Equatable, Sendable, Identifiable {
    public let id: String
    public let email: String
    public let isDisabled: Bool
    public let windows: [LiveLimitWindow]
    public let observedAt: Date?
    /// Plan name such as "Max 5x", when the hub records it.
    public let plan: String?
    /// Why no limits are shown, such as an expired login. Nil when limits loaded.
    public let note: String?

    public init(email: String, isDisabled: Bool, windows: [LiveLimitWindow], observedAt: Date?,
                plan: String? = nil, note: String? = nil) {
        self.id = email
        self.email = email
        self.isDisabled = isDisabled
        self.windows = windows
        self.observedAt = observedAt
        self.plan = plan
        self.note = note
    }

    /// False until limits are known. Never shown as zero.
    public var hasUsageData: Bool { !windows.isEmpty }
}

public enum ClaudeHubState: Equatable, Sendable {
    case loading
    case notConfigured
    case loaded(accounts: [ClaudeHubAccount], fetchedAt: Date)
    case authFailed(statusCode: Int)
    case unreachable
    case failed(String)

    public var message: String? {
        switch self {
        case .loading, .loaded: nil
        case .notConfigured: "Add the hub management key in Settings to see per-account Claude limits."
        case .authFailed(403): "The hub rejected the management key (403). It may have temporarily blocked this Mac after repeated failed attempts. Check the key, wait a while, then update it in Settings."
        case .authFailed: "The hub rejected the management key. Update it in Settings."
        case .unreachable: "The Claude hub is not reachable. Start it, or check the hub URL in Settings."
        case let .failed(text): text
        }
    }
}

public struct ClaudeHubConfiguration: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let baseURL: URL
    public let managementKey: String

    public init(baseURL: URL, managementKey: String) {
        self.baseURL = baseURL
        self.managementKey = managementKey
    }

    /// Identifies this URL and key pair without keeping the key readable. In memory only.
    public var fingerprint: String {
        SHA256.hash(data: Data("\(baseURL.absoluteString)\n\(managementKey)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public var description: String { "ClaudeHubConfiguration(\(baseURL.absoluteString), key: <redacted>)" }
    public var debugDescription: String { description }
}

/// Stops retrying after an auth failure until the URL or key changes.
public struct ClaudeHubAuthGate: Equatable, Sendable {
    private var blockedFingerprint: String?

    public init() {}

    public func allows(_ configuration: ClaudeHubConfiguration) -> Bool {
        blockedFingerprint != configuration.fingerprint
    }

    public mutating func record(_ state: ClaudeHubState, for configuration: ClaudeHubConfiguration) {
        if case .authFailed = state { blockedFingerprint = configuration.fingerprint }
    }
}

/// Hub URL lives in UserDefaults (not secret). The management key lives in the Keychain.
public struct ClaudeHubSettings: Sendable {
    public static let defaultBaseURL = "http://127.0.0.1:8317"
    static let urlDefaultsKey = "claudeHub.baseURL"
    static let keyCredential = CredentialKey(provider: .anthropic, kind: .hubManagementKey)

    private let credentialService: CredentialService
    private let defaults: UserDefaultsBox

    public init(credentialService: CredentialService = CredentialService(store: KeychainCredentialStore()),
                defaults: UserDefaults = .standard) {
        self.credentialService = credentialService
        self.defaults = UserDefaultsBox(defaults)
    }

    public var baseURLString: String {
        get { defaults.value.string(forKey: Self.urlDefaultsKey) ?? Self.defaultBaseURL }
        nonmutating set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == Self.defaultBaseURL {
                defaults.value.removeObject(forKey: Self.urlDefaultsKey)
            } else {
                defaults.value.set(trimmed, forKey: Self.urlDefaultsKey)
            }
        }
    }

    public static func validatedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    public func hasKey() -> Bool { (try? credentialService.hasCredential(for: Self.keyCredential)) ?? false }

    public func saveKey(_ key: String) throws {
        try credentialService.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.keyCredential)
    }

    public func clearKey() throws { try credentialService.removeCredential(for: Self.keyCredential) }

    /// Nil when no key is saved or the saved URL is invalid.
    public func configuration() -> ClaudeHubConfiguration? {
        guard let data = try? credentialService.credential(for: Self.keyCredential),
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty, let url = Self.validatedURL(baseURLString) else { return nil }
        return ClaudeHubConfiguration(baseURL: url, managementKey: key)
    }
}

private struct UserDefaultsBox: @unchecked Sendable {
    let value: UserDefaults
    init(_ value: UserDefaults) { self.value = value }
}

public enum ClaudeProxyHub {
    static let path = "v0/management/auth-files"

    /// Returns nil for malformed JSON. Non-Claude entries are skipped.
    public static func parse(_ data: Data) -> [ClaudeHubAccount]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let files = root["files"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        var accounts: [ClaudeHubAccount] = []
        for file in files {
            guard (file["provider"] as? String)?.lowercased() == "claude" else { continue }
            let email = (file["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (file["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "Unnamed account"
            let quota = file["quota"] as? [String: Any]
            let rawSignals = quota?["signals"] as? [String: Any] ?? [:]
            var signals: [String: Any] = [:]
            for (key, value) in rawSignals { signals[key.lowercased()] = value }
            let windows = [("5h", "Session (5 hours)"), ("7d", "Weekly")].compactMap { id, label -> LiveLimitWindow? in
                guard let used = number(signals["anthropic-ratelimit-unified-\(id)-utilization"]), used.isFinite else { return nil }
                let reset = number(signals["anthropic-ratelimit-unified-\(id)-reset"]).map { Date(timeIntervalSince1970: $0) }
                return LiveLimitWindow(id: "hub-\(email)-\(id)", label: label, usedPercent: used * 100, resetsAt: reset)
            }
            let observed = (quota?["observed_at"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            accounts.append(ClaudeHubAccount(
                email: email,
                isDisabled: file["disabled"] as? Bool ?? false,
                windows: windows,
                observedAt: observed
            ))
        }
        return accounts
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let text as String: Double(text.trimmingCharacters(in: .whitespaces))
        case let number as NSNumber: number.doubleValue
        default: nil
        }
    }

    public static func fetch(
        _ configuration: ClaudeHubConfiguration,
        client: any HTTPClient = URLSessionHTTPClient(redirectPolicy: .credentialAware),
        now: Date = Date()
    ) async -> ClaudeHubState {
        let request = HTTPRequest(
            url: configuration.baseURL.appendingPathComponent(path),
            method: .get,
            headers: ["Authorization": "Bearer \(configuration.managementKey)", "Accept": "application/json"]
        )
        let response: HTTPResponse
        do { response = try await client.send(request) } catch { return .unreachable }
        switch response.statusCode {
        case 200:
            guard let accounts = parse(response.data) else { return .failed("The Claude hub returned data LimitBar could not read.") }
            return .loaded(accounts: accounts, fetchedAt: now)
        case 401, 403:
            return .authFailed(statusCode: response.statusCode)
        default:
            return .failed("The Claude hub answered with an unexpected status (\(response.statusCode)).")
        }
    }
}

// MARK: Logins read straight from the hub's own files

/// One Claude login the hub saved in `~/.cli-proxy-api`. LimitBar only reads it,
/// never refreshes or rewrites it, because the hub owns the login.
public struct ClaudeHubLocalLogin: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let email: String
    public let accessToken: String
    public let isDisabled: Bool
    public let expiresAt: Date?
    public let rateLimitTier: String?

    public init(email: String, accessToken: String, isDisabled: Bool, expiresAt: Date?, rateLimitTier: String?) {
        self.email = email
        self.accessToken = accessToken
        self.isDisabled = isDisabled
        self.expiresAt = expiresAt
        self.rateLimitTier = rateLimitTier
    }

    /// "default_claude_max_5x" becomes "Max 5x".
    public var planName: String? {
        guard let tier = rateLimitTier?.lowercased() else { return nil }
        if let range = tier.range(of: "max") {
            let multiplier = tier[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            return multiplier.isEmpty ? "Max" : "Max \(multiplier)"
        }
        if tier.contains("pro") { return "Pro" }
        return nil
    }

    /// Subscription type used to decide whether per-model limits are shown.
    var subscriptionType: String? {
        guard let tier = rateLimitTier?.lowercased() else { return nil }
        if tier.contains("max") { return "max" }
        if tier.contains("pro") { return "pro" }
        return nil
    }

    public var description: String { "ClaudeHubLocalLogin(\(email), token: <redacted>)" }
    public var debugDescription: String { description }
}

public enum ClaudeHubLocalFiles {
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cli-proxy-api", isDirectory: true)
    }

    /// Nil for files that are not Claude logins or have no token.
    public static func parseLogin(_ data: Data) -> ClaudeHubLocalLogin? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["type"] as? String)?.lowercased() == "claude",
              let token = root["access_token"] as? String, !token.isEmpty else { return nil }
        let email = (root["email"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Unnamed account"
        let iso = ISO8601DateFormatter()
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expires = (root["expired"] as? String).flatMap { iso.date(from: $0) ?? isoFractional.date(from: $0) }
        return ClaudeHubLocalLogin(
            email: email,
            accessToken: token,
            isDisabled: root["disabled"] as? Bool ?? false,
            expiresAt: expires,
            rateLimitTier: root["rate_limit_tier"] as? String
        )
    }

    /// Claude logins in the hub folder, sorted by email. Empty when there is no hub.
    public static func load(directory: URL = defaultDirectory) -> [ClaudeHubLocalLogin] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { name -> ClaudeHubLocalLogin? in
                guard let data = FileManager.default.contents(atPath: directory.appendingPathComponent(name).path),
                      data.count < 1_000_000 else { return nil }
                return parseLogin(data)
            }
            .sorted { $0.email.localizedCaseInsensitiveCompare($1.email) == .orderedAscending }
    }

    /// Asks Anthropic for each login's limits, the same request the normal Claude row makes.
    public static func fetch(
        logins: [ClaudeHubLocalLogin],
        client: any ClaudeRateLimitsFetching,
        now: Date = Date()
    ) async -> ClaudeHubState {
        var accounts: [ClaudeHubAccount] = []
        for login in logins {
            if Task.isCancelled { return .loading }
            if let expires = login.expiresAt, expires <= now {
                accounts.append(account(login, windows: [], observedAt: nil,
                                        note: "The hub has not renewed this login yet. It usually does within a few minutes."))
                continue
            }
            switch await client.fetchRateLimits(accessToken: login.accessToken) {
            case let .success(snapshot):
                let windows = snapshot.displayLimits(forSubscriptionType: login.subscriptionType).map { limit in
                    LiveLimitWindow(
                        id: "hub-\(login.email)-\(limit.kind)-\(limit.scopeDisplayName ?? "all")",
                        label: limit.displayLabel,
                        usedPercent: limit.percentUsed,
                        resetsAt: limit.resetsAt
                    )
                }
                accounts.append(account(login, windows: windows, observedAt: snapshot.fetchedAt,
                                        note: windows.isEmpty ? "Anthropic returned no limits for this account." : nil))
            case .failure(.expiredLogin):
                accounts.append(account(login, windows: [], observedAt: nil,
                                        note: "The hub has not renewed this login yet. It usually does within a few minutes."))
            case .failure(.cancelled):
                return .loading
            case let .failure(failure):
                accounts.append(account(login, windows: [], observedAt: nil, note: failure.displayText))
            }
        }
        return .loaded(accounts: accounts, fetchedAt: now)
    }

    private static func account(_ login: ClaudeHubLocalLogin, windows: [LiveLimitWindow], observedAt: Date?, note: String?) -> ClaudeHubAccount {
        ClaudeHubAccount(email: login.email, isDisabled: login.isDisabled, windows: windows,
                         observedAt: observedAt, plan: login.planName, note: note)
    }
}
