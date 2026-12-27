import AppKit
import UserNotifications
import MooringsCore

/// Tells what happens while the menu is closed: a server that is ready, a server that died, an agent that needs its user.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private unowned let model: AppModel
    private let center = UNUserNotificationCenter.current()

    init(_ model: AppModel) {
        self.model = model
        super.init()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: "ready", actions: [UNNotificationAction(identifier: "open", title: tr("Ouvrir"))],
                intentIdentifiers: []),
            UNNotificationCategory(
                identifier: "crashed",
                actions: [
                    UNNotificationAction(identifier: "log", title: tr("Voir les logs")),
                    UNNotificationAction(identifier: "relaunch", title: tr("Relancer"))
                ],
                intentIdentifiers: []),
            UNNotificationCategory(
                identifier: "agent", actions: [UNNotificationAction(identifier: "show", title: tr("Y aller"))], intentIdentifiers: [])
        ])
    }

    /// Asked at the first launch, when the reason is clear; macOS shows the question only once.
    func requestPermission() {
        guard Stored.notifies else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func called(by agent: LiveSession, title: String, detail: String) {
        guard Stored.notifiesAgents else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detail
        content.sound = .default
        content.categoryIdentifier = "agent"
        content.userInfo = ["agent": agent.id]
        let request = UNNotificationRequest(identifier: Self.id(agent.id), content: content, trigger: nil)
        Task {
            // The first agent to finish is as good a reason to ask as the first launch.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    /// Their user is back at them.
    func withdraw(agents: Set<String>) {
        center.removeDeliveredNotifications(withIdentifiers: agents.map(Self.id))
    }

    private static func id(_ agent: String) -> String { "agent@" + agent }

    func ready(_ launch: AppModel.Launch, title: String, worktree: String, url: URL) {
        send("ready", launch, title: tr("\(title) est prêt"), body: tr("\(worktree) sur \(url.absoluteString)"), url: url)
    }

    func crashed(_ launch: AppModel.Launch, title: String, detail: String) {
        send("crashed", launch, title: tr("\(title) a planté"), body: detail, sound: .default)
    }

    private func send(
        _ category: String, _ launch: AppModel.Launch, title: String, body: String, url: URL? = nil,
        sound: UNNotificationSound? = nil
    ) {
        guard Stored.notifies else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound
        content.categoryIdentifier = category
        var info = ["worktree": launch.worktree]
        info["target"] = launch.target
        info["url"] = url?.absoluteString
        content.userInfo = info
        // One per server: the latest state replaces the previous one.
        let id = launch.worktree + "@" + (launch.target ?? "")
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        if let agent = info["agent"] as? String {
            if response.actionIdentifier != UNNotificationDismissActionIdentifier { await model.show(agent: agent) }
            return
        }
        guard let worktree = info["worktree"] as? String else { return }
        let launch = AppModel.Launch(worktree: worktree, target: info["target"] as? String)
        let url = (info["url"] as? String).flatMap(URL.init(string:))
        await handle(response.actionIdentifier, launch, url)
    }

    private func handle(_ action: String, _ launch: AppModel.Launch, _ url: URL?) {
        switch action {
        case "relaunch": model.relaunch(launch)
        case "log": model.openLog(Launcher.logURL(for: launch.worktree, target: launch.target))
        case UNNotificationDismissActionIdentifier: break
        default: if let url { NSWorkspace.shared.open(url) } else { model.openMenu() }
        }
    }
}
