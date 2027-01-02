//
//  AutoRefreshManager.swift
//  SideStore
//
//  Renews the installed apps by itself a few days before they expire. Only in our build.
//

@preconcurrency import BackgroundTasks
import CoreData
import Foundation
import UserNotifications

/// Three occasions to renew, all going through `refreshIfNeeded`: iOS waking the app up (BGTaskScheduler),
/// SideStore being opened, and an hourly check while the process is alive.
actor AutoRefreshManager {
    static let shared = AutoRefreshManager()

    /// How long before the expiration it starts trying. iOS chooses when to wake the app, so leave room for several tries.
    private static let margin: TimeInterval = 3 * 24 * 60 * 60
    private static let wakeUpInterval: TimeInterval = 6 * 60 * 60
    private static let checkInterval: UInt64 = 60 * 60 * 1_000_000_000
    private static let stuckAfter: TimeInterval = 10 * 60
    private static let longTaskSuffix = ".renew-long"

    private var startedAt: Date?
    private var lastAttempt: Date?

    private init() {}

    // Read from Info.plist, because signing rewrites them together with the bundle identifier.
    private static var taskIdentifiers: [String] {
        Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
    }

    /// Must be called before the app finishes launching.
    nonisolated func registerBackgroundTasks() {
        for identifier in Self.taskIdentifiers {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                Self.run(task)
            }
            debugLog("[AutoRefresh] Registered \(identifier): \(registered)")
        }
    }

    nonisolated func scheduleBackgroundTasks() {
        for identifier in Self.taskIdentifiers {
            let request: BGTaskRequest
            if identifier.hasSuffix(Self.longTaskSuffix) {
                let processing = BGProcessingTaskRequest(identifier: identifier)
                processing.requiresNetworkConnectivity = true
                request = processing
            } else {
                request = BGAppRefreshTaskRequest(identifier: identifier)
            }
            request.earliestBeginDate = Date(timeIntervalSinceNow: Self.wakeUpInterval)
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                debugLog("[AutoRefresh] Could not schedule \(identifier): \(error)")
            }
        }
    }

    /// Checks now and then every hour, as long as the process is alive.
    nonisolated func startPeriodicChecks() {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                await Self.shared.refreshIfNeeded(reason: "periodic check")
                try? await Task.sleep(nanoseconds: Self.checkInterval)
            }
        }
    }

    private static func run(_ task: BGTask) {
        debugLog("[AutoRefresh] Woken up by iOS: \(task.identifier)")
        shared.scheduleBackgroundTasks()

        let completion = BackgroundTaskCompletion(task)
        task.expirationHandler = {
            debugLog("[AutoRefresh] iOS ended the background time")
            completion.finish(success: false)
        }
        Task.detached(priority: .userInitiated) {
            completion.finish(success: await shared.refreshIfNeeded(reason: "background task"))
        }
    }

    /// - Returns: false if a renewal was needed and didn't succeed.
    @discardableResult
    func refreshIfNeeded(reason: String, minimumInterval: TimeInterval = 30 * 60) async -> Bool {
        guard UserDefaults.standard.isBackgroundRefreshEnabled else { return true }
        if let startedAt, Date().timeIntervalSince(startedAt) < Self.stuckAfter { return true }
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < minimumInterval { return true }

        let start = Date()
        self.startedAt = start
        defer { if self.startedAt == start { self.startedAt = nil } }

        do {
            try await DatabaseManager.shared.start()
        } catch {
            debugLog("[AutoRefresh] Database not available: \(error)")
            return false
        }

        // Not signed in yet, or the user is already installing or renewing something.
        guard AuthManager.shared.hasStoredXcodeToken, !AppManager.shared.isActivelyManagingAnyApp else { return true }

        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        let deadline = Date(timeIntervalSinceNow: Self.margin)
        let apps: [InstalledApp] = await context.perform {
            let apps = InstalledApp.fetchAppsForBackgroundRefresh(in: context)
            return apps.contains { $0.expirationDate < deadline } ? apps : []
        }
        guard !apps.isEmpty else { return true }

        debugLog("[AutoRefresh] Renewing \(apps.count) app(s), reason: \(reason)")
        await Self.waitForTunnel()

        // Something else may have started while waiting.
        guard !AppManager.shared.isActivelyManagingAnyApp else { return true }
        self.lastAttempt = Date()

        let renewed = await Self.refresh(apps)
        withExtendedLifetime(context) {}
        debugLog("[AutoRefresh] Renewed: \(renewed)")
        if renewed {
            await Self.notifyRenewed()
        }
        return renewed
    }

    /// At launch, and after iOS suspended the app, the local WireGuard server needs some seconds to be reachable.
    /// If it never is, the renewal below fails and records the reason in Refresh Attempts.
    private static func waitForTunnel() async {
        if UserDefaults.standard.enableEMPforWireguard {
            try? await startEMProxy()
        }
        for _ in 0..<20 {
            if case .success = await isMinimuxerReady() { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private static func refresh(_ apps: [InstalledApp]) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            do {
                _ = try AppManager.shared.backgroundRefresh(apps) { result in
                    guard case .success(let results) = result, !results.isEmpty else {
                        continuation.resume(returning: false)
                        return
                    }
                    let succeeded = results.values.allSatisfy { if case .success = $0 { return true } else { return false } }
                    continuation.resume(returning: succeeded)
                }
            } catch {
                debugLog("[AutoRefresh] Could not start: \(error)")
                continuation.resume(returning: false)
            }
        }
    }

    private static func notifyRenewed() async {
        let content = UNMutableNotificationContent()
        content.title = "App rinnovate"
        content.body = "SideStore ha rinnovato le app da solo: valgono altri 7 giorni."
        let request = UNNotificationRequest(identifier: "auto-refresh-done", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// A BGTask must be completed exactly once, by the work or by its expiration.
private final class BackgroundTaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var task: BGTask?

    init(_ task: BGTask) {
        self.task = task
    }

    func finish(success: Bool) {
        let task = self.lock.withLock { () -> BGTask? in
            defer { self.task = nil }
            return self.task
        }
        task?.setTaskCompleted(success: success)
    }
}
