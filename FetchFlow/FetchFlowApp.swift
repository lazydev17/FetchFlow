import SwiftUI
import AppKit

@main
struct FetchFlowApp: App {
    // A single manager/session is shared by every window scene.
    @StateObject private var torrentManager: TorrentManager

    init() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        let isTestEnvironment = env["XCTestConfigurationFilePath"] != nil
            || args.contains("-FetchFlowUITestMode")

        if isTestEnvironment {
            let suiteName = "com.ios.FetchFlow.test-host.\(ProcessInfo.processInfo.processIdentifier)"
            let testDefaults = UserDefaults(suiteName: suiteName) ?? .standard
            testDefaults.removePersistentDomain(forName: suiteName)
            EngineSettings.userDefaults = testDefaults
            EngineSettings.batteryStateProvider = { false }

            let tempSupport = FileManager.default.temporaryDirectory
                .appendingPathComponent("FetchFlowTestHost-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            let engine = TorrentWrapper(supportDirectory: tempSupport.path, offlineMode: true)
            _torrentManager = StateObject(wrappedValue: TorrentManager(
                engine: engine,
                defaults: testDefaults,
                interfaceResolver: { _ in nil },
                completionNotifier: { _ in },
                observeSystemNotifications: false
            ))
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
