import Foundation
import UserNotifications

/// Warns two minutes before shareparty turns itself off (CONCEPT.md "Automatic off"), with a "Keep on"
/// action that starts the clock over. Uses a scheduled local notification, so it shows at the right
/// time without the app doing anything; every change of the deadline replaces it.
@MainActor
final class AutoOffNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Called when the owner picks "Keep on" in the notification.
    var onKeepOn: (() -> Void)?

    static let warningLead: TimeInterval = 120
    private nonisolated static let requestID = "me.raddatz.shareparty.auto-off-warning"
    private nonisolated static let categoryID = "AUTO_OFF_WARNING"
    private nonisolated static let keepOnAction = "KEEP_ON"

    private let center = UNUserNotificationCenter.current()
    private var authorizationRequested = false

    override init() {
        super.init()
        center.delegate = self
        let keepOn = UNNotificationAction(identifier: Self.keepOnAction, title: String(localized: "Keep on"), options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryID, actions: [keepOn], intentIdentifiers: []),
        ])
    }

    /// Replaces the pending warning with one for `offAt`, or just removes it for nil. A deadline less
    /// than two minutes away gets no warning.
    func schedule(offAt: Date?) {
        // Serialized: each change waits for the previous one, so a stale warning can't be added after
        // a newer deadline removed it.
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            await self?.replace(with: offAt)
        }
    }

    private var work: Task<Void, Never>?

    private func replace(with offAt: Date?) async {
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.requestID])
        guard let offAt else { return }
        let lead = offAt.timeIntervalSinceNow - Self.warningLead
        guard lead > 1 else { return }

        if !authorizationRequested {
            // Asks once per launch; macOS only shows the prompt the first time.
            authorizationRequested = true
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "shareparty turns off in 2 minutes")
        content.body = String(localized: "At \(offAt.formatted(date: .omitted, time: .shortened)) the server stops, and internet access with it.")
        content.categoryIdentifier = Self.categoryID
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, offAt.timeIntervalSinceNow - Self.warningLead),
                                                        repeats: false)
        try? await center.add(UNNotificationRequest(identifier: Self.requestID, content: content, trigger: trigger))
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.notification.request.identifier == Self.requestID,
              response.actionIdentifier == Self.keepOnAction else { return }
        await keepOn()
    }

    private func keepOn() { onKeepOn?() }
}
