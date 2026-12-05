import SwiftUI
import LimitBarCore

// Per-account Claude limits from a local CLIProxyAPI hub. The management key
// stays in Keychain; only the hub URL is kept in UserDefaults.

@MainActor
@Observable
final class ClaudeHubModel {
    static let shared = ClaudeHubModel()
    private(set) var state: ClaudeHubState = .loading
    private(set) var isRefreshing = false
    private var gate = ClaudeHubAuthGate()
    let settings = ClaudeHubSettings()

    private var lastLocalFetch: Date?
    /// The usage endpoint rate-limits, so each hub account is asked at most this often.
    private let localMinimumInterval: TimeInterval = 120
    private let usageClient = ClaudeOAuthUsageClient(httpClient: URLSessionHTTPClient())

    /// True when the hub's own login files were found on this Mac.
    private(set) var usesLocalFiles = false

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        // First choice: read each account's login from the hub's folder and ask
        // Anthropic directly, the same way the normal Claude row works. No key needed.
        let logins = ClaudeHubLocalFiles.load()
        if !logins.isEmpty {
            usesLocalFiles = true
            if !force, let last = lastLocalFetch, Date().timeIntervalSince(last) < localMinimumInterval,
               case .loaded = state { return }
            isRefreshing = true
            defer { isRefreshing = false }
            let result = await ClaudeHubLocalFiles.fetch(logins: logins, client: usageClient)
            if case .loaded = result { lastLocalFetch = Date() }
            if result != .loading { state = result }
            return
        }
        usesLocalFiles = false
        // Fallback: a hub on another machine, read through its management key.
        guard let configuration = settings.configuration() else {
            state = .notConfigured
            return
        }
        // After a 401/403, wait for a new key or URL instead of retrying.
        guard gate.allows(configuration) else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let result = await ClaudeProxyHub.fetch(configuration)
        gate.record(result, for: configuration)
        state = result
    }

    func runWhileVisible() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func save(urlText: String, key: String) async throws {
        guard ClaudeHubSettings.validatedURL(urlText) != nil else { throw ClaudeHubInputError.invalidURL }
        gate = ClaudeHubAuthGate()
        settings.baseURLString = urlText
        if !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try settings.saveKey(key)
        }
        state = .loading
        await refresh()
    }

    func clear() {
        try? settings.clearKey()
        state = .notConfigured
    }
}

enum ClaudeHubInputError: Error, LocalizedError {
    case invalidURL
    var errorDescription: String? { "Enter a hub address that starts with http:// or https://." }
}

struct ClaudeHubSectionView: View {
    let state: ClaudeHubState

    var body: some View {
        if state != .notConfigured { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Claude (CLI proxy)")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if case let .loaded(_, fetchedAt) = state {
                    Text("Fetched \(fetchedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if case .loading = state {
                ProgressView().controlSize(.small)
            }
            if let message = state.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case let .loaded(accounts, _) = state {
                if accounts.isEmpty {
                    Text("The hub has no Claude accounts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(accounts) { account in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(account.email + (account.plan.map { " · \($0)" } ?? "") + (account.isDisabled ? " · turned off in the hub" : ""))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if account.hasUsageData {
                            ForEach(account.windows) { window in
                                PercentRateLimitRowView(
                                    label: window.label,
                                    percentUsed: window.usedPercent,
                                    severity: .unknown,
                                    resetsAt: window.resetsAt,
                                    isActive: false,
                                    insight: nil,
                                    anomaly: nil,
                                    insightsStorageAvailable: false,
                                    showsAnalysis: false
                                )
                            }
                        } else {
                            Text(account.note ?? "No data yet. Limits appear after a message passes through this account.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !accounts.isEmpty {
                    Text("These are the accounts your CLI proxy uses. If one is also your normal Claude login, it shows in both places.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ClaudeHubSheet: View {
    let model: ClaudeHubModel
    @Environment(\.dismiss) private var dismiss
    @State private var urlText: String
    @State private var key = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(model: ClaudeHubModel) {
        self.model = model
        _urlText = State(initialValue: model.settings.baseURLString)
    }

    private var hasSavedKey: Bool { model.settings.hasKey() }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Claude hub")
                    .font(.system(size: 16, weight: .bold))
                Text("Show 5-hour and 7-day limits for each Claude account in your local CLIProxyAPI hub.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                SettingsField("Hub address") {
                    TextField(ClaudeHubSettings.defaultBaseURL, text: $urlText).labelsHidden()
                }
                SettingsField("Management key") {
                    SecureField(hasSavedKey ? "Enter a new key to replace the saved one" : "Paste the key", text: $key)
                        .labelsHidden()
                }
                Label(
                    hasSavedKey ? "A key is saved in Keychain. It is never displayed again." : "Saved only in your macOS Keychain. It is never displayed again.",
                    systemImage: "lock"
                )
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTone.warning.foreground)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            Divider()
            HStack(spacing: 8) {
                if hasSavedKey {
                    Button("Clear Key") {
                        model.clear()
                        dismiss()
                    }
                    .buttonStyle(SettingsButtonStyle(.danger))
                }
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .buttonStyle(SettingsButtonStyle(.normal))
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { await save() }
                }
                .buttonStyle(SettingsButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || (key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasSavedKey))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(SettingsPalette.cardInset)
        }
        .font(.system(size: 13))
        .frame(width: 540)
        .background(SettingsPalette.card)
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await model.save(urlText: urlText, key: key)
            key = ""
            dismiss()
        } catch let error as ClaudeHubInputError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "LimitBar could not save the key to Keychain."
        }
    }
}
