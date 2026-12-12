import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class ChatNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var route: ChannelAlert? {
        didSet {
            UserDefaults.standard.set(route.flatMap { try? JSONEncoder().encode($0) }, forKey: routeKey)
        }
    }

    private let scope: String
    private var routeKey: String { "pendingChannelAlert." + scope }

    override init() {
        #if DEBUG
        scope = DemoChatAPI.scenario.map { "demo:" + $0 } ?? "server"
        #else
        scope = "server"
        #endif
        super.init()
        if scope.hasPrefix("demo:"), ProcessInfo.processInfo.arguments.contains("--reset-test-session") {
            UserDefaults.standard.removeObject(forKey: routeKey)
        }
        if let saved = UserDefaults.standard.data(forKey: routeKey) {
            route = try? JSONDecoder().decode(ChannelAlert.self, from: saved)
        }
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func show(_ alert: ChannelAlert, count: Int) {
        let content = UNMutableNotificationContent()
        content.title = alert.channel
        content.body = String.localizedStringWithFormat(String(localized: "notification.body"), count)
        content.sound = .default
        content.userInfo = ["account": alert.account, "channel": alert.channel, "scope": scope]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func clear(account: String) {
        if route?.account == account { route = nil }
        let center = UNUserNotificationCenter.current()
        let scope = scope
        center.getDeliveredNotifications { items in
            let identifiers = items.filter {
                $0.request.content.userInfo["account"] as? String == account &&
                $0.request.content.userInfo["scope"] as? String == scope
            }
                .map { $0.request.identifier }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }
        center.getPendingNotificationRequests { items in
            let identifiers = items.filter {
                $0.content.userInfo["account"] as? String == account &&
                $0.content.userInfo["scope"] as? String == scope
            }
                .map(\.identifier)
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in completionHandler([.banner, .list, .sound]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let info = response.notification.request.content.userInfo
        let account = info["account"] as? String
        let channel = info["channel"] as? String
        let alertScope = info["scope"] as? String
        let tapped = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task { @MainActor in
            if tapped, alertScope == scope, let account, let channel {
                route = ChannelAlert(account: account, channel: channel)
            }
            completionHandler()
        }
    }
}
