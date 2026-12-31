import Foundation

/// The app against simulated services (`make sim`, `make test`). `Tests/sim/run.sh`
/// starts them and sets the environment read here. Settings and secrets then
/// come from that environment only: the real ones are neither read nor written.
@MainActor
struct Simulation {
    /// Set in the app and the tests while they run under `run.sh`.
    static let current = Simulation(environment: ProcessInfo.processInfo.environment)

    /// Working folder of this simulation; removed when it ends.
    let folder: URL
    private let environment: [String: String]

    init?(environment: [String: String]) {
        guard let path = environment["PODFLOW_SIMULATION"], !path.isEmpty else { return nil }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        self.environment = environment
    }

    var claude: ClaudeSetup { ClaudeSetup(binaryOverride: value("PODFLOW_SIM_CLAUDE")) }

    var reporter: EventReporter { EventReporter(logDirectory: folder.appendingPathComponent("logs", isDirectory: true)) }

    /// Fresh settings of one simulated Mac, with its own episodes folder.
    func settings(mac: String = "mac") -> SettingsStore {
        let suite = "at.laufendentdecken.podflow.simulation.\(folder.lastPathComponent).\(mac)"
        let defaults = UserDefaults(suiteName: suite) ?? UserDefaults()
        defaults.removePersistentDomain(forName: suite)
        let keychain = MemoryKeychain()
        for secret in SettingsStore.Secret.allCases {
            try? keychain.write(account: secret.rawValue, value: value(secret.rawValue))
        }
        let settings = SettingsStore(defaults: defaults, keychain: keychain)
        settings.backendURL = value(EnvName.backendURL)
        settings.auphonicPreset = value(EnvName.auphonicPreset)
        settings.wordpressServer = value("PODFLOW_SITE")
        settings.coverBaseURL = value("PODFLOW_SITE") + "/data/"
        settings.ftpHost = "127.0.0.1"
        settings.ftpPort = value("PODFLOW_SIM_FTP_PORT")
        settings.episodesFolder = folder.appendingPathComponent("episodes/\(mac)").path
        settings.onboardingCompleted = true
        return settings
    }

    /// Empty when unset: a missing value must fail, not fall back to a real service.
    private func value(_ name: String) -> String { environment[name] ?? "" }
}
