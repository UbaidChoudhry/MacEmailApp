import AppKit
import Foundation
import SwiftData
import UserNotifications

@MainActor
final class NotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    var onOpenThread: ((String, String) -> Void)?

    /// `swift run` executes a bare Mach-O binary rather than an application bundle.
    /// UserNotifications asserts if it is initialized in that environment, so keep
    /// notifications available only from a real `.app` bundle.
    private let center: UNUserNotificationCenter?
    let isAvailable: Bool

    override init() {
        isAvailable = Bundle.main.bundleURL.pathExtension == "app"
        center = isAvailable ? UNUserNotificationCenter.current() : nil
        super.init()
        center?.delegate = self
        if center != nil {
            Task { await refreshAuthorizationStatus() }
        }
    }

    func requestAuthorizationIfNeeded() async {
        guard let center else { return }
        await refreshAuthorizationStatus()
        guard authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        await refreshAuthorizationStatus()
    }

    func post(_ candidates: [NewInboxMessage], context: ModelContext) async {
        guard let center else { return }
        for candidate in candidates {
            let key = "\(candidate.accountKey):\(candidate.messageID)"
            let descriptor = FetchDescriptor<NotificationDeduplication>(predicate: #Predicate { $0.key == key })
            guard (try? context.fetch(descriptor).first) == nil else { continue }

            let content = UNMutableNotificationContent()
            content.title = candidate.sender
            content.body = candidate.subject
            content.sound = .default
            content.userInfo = ["accountKey": candidate.accountKey, "threadID": candidate.threadID]
            let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
            try? await center.add(request)
            context.insert(NotificationDeduplication(accountKey: candidate.accountKey, gmailMessageID: candidate.messageID))
        }
        try? context.save()
    }

    func updateBadge(unreadCount: Int) {
        NSApplication.shared.dockTile.badgeLabel = unreadCount == 0 ? nil : String(unreadCount)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let accountKey = response.notification.request.content.userInfo["accountKey"] as? String
        let threadID = response.notification.request.content.userInfo["threadID"] as? String
        guard let accountKey, let threadID else { return }
        await MainActor.run { onOpenThread?(accountKey, threadID) }
    }

    private func refreshAuthorizationStatus() async {
        guard let center else { return }
        authorizationStatus = await center.notificationSettings().authorizationStatus
    }
}
