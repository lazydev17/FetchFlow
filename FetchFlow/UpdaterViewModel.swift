//
//  UpdaterViewModel.swift
//  FetchFlow
//
//  Manages Sparkle 2 automatic updates and user-initiated checks.
//

import SwiftUI
import Combine
import Sparkle

@MainActor
final class UpdaterViewModel: NSObject, ObservableObject {
    static let shared = UpdaterViewModel()

    @Published var canCheckForUpdates: Bool = false
    @Published var automaticallyChecksForUpdates: Bool = true {
        didSet {
            updaterController.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    private let updaterController: SPUStandardUpdaterController

    static func isTestEnvironment(environment: [String: String], arguments: [String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
            || arguments.contains("-FetchFlowUITestMode")
            || environment["FETCHFLOW_E2E_STORAGE_ISOLATION"] == "1"
    }

    private override init() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        let isTestEnvironment = Self.isTestEnvironment(environment: env, arguments: args)

        // Initialize Sparkle 2 standard updater controller programmatically
        updaterController = SPUStandardUpdaterController(
            startingUpdater: !isTestEnvironment,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )

        super.init()

        self.automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates

        // Observe canCheckForUpdates via KVO publisher
        updaterController.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }
}
