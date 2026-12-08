import Foundation
import ServiceManagement

extension Notification.Name {
    static let localRefreshSettingsDidChange = Notification.Name("LimitBar.localRefreshSettingsDidChange")
}

enum LocalRefreshCadence: Int, CaseIterable {
    case fiveSeconds = 5
    case fifteenSeconds = 15
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300

    var seconds: TimeInterval { TimeInterval(rawValue) }

    var displayName: String {
        rawValue >= 60 ? "Every \(rawValue / 60) minute\(rawValue == 60 ? "" : "s")" : "Every \(rawValue) seconds"
    }
}

struct LocalRefreshSettingsStore {
    static let storageKey = "LimitBar.localRefreshSettingsJSON"

    private struct Envelope: Codable {
        let version: Int
        let cadenceSeconds: Int
    }

    private static let currentVersion = 1
    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter

    init(defaults: UserDefaults = .standard, notificationCenter: NotificationCenter = .default) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
    }

    var cadence: LocalRefreshCadence {
        get {
            guard let data = defaults.data(forKey: Self.storageKey),
                  let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  envelope.version == Self.currentVersion,
                  let cadence = LocalRefreshCadence(rawValue: envelope.cadenceSeconds) else {
                return .oneMinute
            }
            return cadence
        }
        nonmutating set {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let envelope = Envelope(version: Self.currentVersion, cadenceSeconds: newValue.rawValue)
            guard let data = try? encoder.encode(envelope) else { return }
            defaults.set(data, forKey: Self.storageKey)
            notificationCenter.post(name: .localRefreshSettingsDidChange, object: nil)
        }
    }
}


/// Opens LimitBar when you log in. It is switched on the first time the app runs from /Applications.
/// After that the choice is yours: the switch in Settings turns it off and it stays off.
enum LaunchAtLogin {
    private static let configuredKey = "LimitBar.launchAtLoginConfigured"

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard SMAppService.mainApp.status != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard SMAppService.mainApp.status == .enabled else { return }
            try SMAppService.mainApp.unregister()
        }
    }

    static func enableOnFirstRun(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: configuredKey) else { return }
        guard Bundle.main.bundleURL.path.hasPrefix("/Applications/") else { return }
        do {
            try setEnabled(true)
            defaults.set(true, forKey: configuredKey)
        } catch {
            // Leave the flag unset so the next launch tries again.
        }
    }
}
