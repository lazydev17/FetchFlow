import SwiftUI
import AppKit

struct LaunchTestConfiguration: Equatable {
    let defaultsSuiteName: String
    let resetsDefaults: Bool
    let supportDirectoryPath: String
    let usesOfflineEngine: Bool
    let downloadDirectoryPath: String?

    static func resolve(
        environment: [String: String],
        arguments: [String],
        processIdentifier: Int32 = ProcessInfo.processInfo.processIdentifier,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> LaunchTestConfiguration? {
        let isTestHost = environment["XCTestConfigurationFilePath"] != nil
        let isUITestMode = arguments.contains("-FetchFlowUITestMode")
        let isE2EStorageIsolation = environment["FETCHFLOW_E2E_STORAGE_ISOLATION"] == "1"
        guard isTestHost || isUITestMode || isE2EStorageIsolation else { return nil }

        let usesOfflineEngine = isTestHost || isUITestMode
        let explicitSuite = nonEmpty(environment["FETCHFLOW_TEST_DEFAULTS_SUITE"])
        let explicitSupport = nonEmpty(environment["FETCHFLOW_SUPPORT_DIR"])
        let defaultSuitePrefix = usesOfflineEngine ? "com.ios.FetchFlow.test-host" : "com.ios.FetchFlow.e2e"
        let suiteName = explicitSuite ?? "\(defaultSuitePrefix).\(processIdentifier)"
        let supportPrefix = usesOfflineEngine ? "FetchFlowTestHost" : "FetchFlowE2E"
        let supportPath = explicitSupport ?? temporaryDirectory
            .appendingPathComponent("\(supportPrefix)-\(processIdentifier)", isDirectory: true)
            .path
        let downloadPath = usesOfflineEngine ? nil : nonEmpty(environment["FETCHFLOW_E2E_DOWNLOAD_DIR"])

        return LaunchTestConfiguration(
            defaultsSuiteName: suiteName,
            resetsDefaults: explicitSuite == nil,
            supportDirectoryPath: supportPath,
            usesOfflineEngine: usesOfflineEngine,
            downloadDirectoryPath: downloadPath
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

@main
struct FetchFlowApp: App {
    // A single manager/session is shared by every window scene.
    @StateObject private var torrentManager: TorrentManager

    init() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments

        if let testConfiguration = LaunchTestConfiguration.resolve(environment: env, arguments: args) {
            let testDefaults = UserDefaults(suiteName: testConfiguration.defaultsSuiteName) ?? .standard
            if testConfiguration.resetsDefaults {
                testDefaults.removePersistentDomain(forName: testConfiguration.defaultsSuiteName)
            }
            EngineSettings.userDefaults = testDefaults
            if testConfiguration.usesOfflineEngine {
                EngineSettings.batteryStateProvider = { false }
            }
            if let downloadDirectoryPath = testConfiguration.downloadDirectoryPath {
                testDefaults.set(downloadDirectoryPath, forKey: EngineSettings.customSavePathKey)
                testDefaults.removeObject(forKey: EngineSettings.customSavePathBookmarkKey)
                // Local-loopback E2E uses a local tracker; avoid unrelated discovery prompts/noise.
                testDefaults.set(false, forKey: EngineSettings.enableDHTKey)
                testDefaults.set(false, forKey: EngineSettings.enableLSDKey)
                testDefaults.set(false, forKey: EngineSettings.enableUPnPKey)
                testDefaults.set(false, forKey: EngineSettings.notifyOnCompletionKey)
            }

            let engine = TorrentWrapper(
                supportDirectory: testConfiguration.supportDirectoryPath,
                offlineMode: testConfiguration.usesOfflineEngine
            )
            let manager: TorrentManager
            if testConfiguration.usesOfflineEngine {
                manager = TorrentManager(
                    engine: engine,
                    defaults: testDefaults,
                    interfaceResolver: { _ in nil },
                    completionNotifier: { _ in },
                    observeSystemNotifications: false
                )
            } else {
                manager = TorrentManager(
                    engine: engine,
                    defaults: testDefaults,
                    now: Date.init,
                    interfaceResolver: { mode in
                        NetworkInterfaceService.shared.resolveBoundInterface(mode: mode)
                    },
                    completionNotifier: nil,
                    observeSystemNotifications: true
                )
            }
            _torrentManager = StateObject(wrappedValue: manager)
        } else {
            _torrentManager = StateObject(wrappedValue: TorrentManager())
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(torrentManager)
                .tint(Color.accentColor)
                .background(WindowConfigurator())
        }
        .defaultSize(width: 900, height: 600)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView()
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings") {
                    SettingsWindowController.show()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            
            CommandGroup(replacing: .newItem) {
                Button("Add Torrent or Magnet") {
                    NotificationCenter.default.post(name: .openAddTorrentSheet, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject private var updaterModel = UpdaterViewModel.shared

    var body: some View {
        Button("Check for Updates") {
            updaterModel.checkForUpdates()
        }
        .disabled(!updaterModel.canCheckForUpdates)
    }
}

extension Notification.Name {
    static let openAddTorrentSheet = Notification.Name("openAddTorrentSheet")
}

// MARK: - Window Chrome Configurator

struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
