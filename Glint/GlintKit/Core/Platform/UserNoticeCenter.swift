// GlintCore platform · UserNoticeCenter: the live UserNoticePosting over UNUserNotificationCenter. One request
// per kind (the kind is the identifier, so a repost replaces), delivered immediately, and the delegate reports the
// kinds the user taps. UNUserNotificationCenter needs a bundled process: the center is touched only inside the
// app, never at construction, so building the live Services in glint-dev stays safe.
//
// `install()` sets the delegate; the app calls it in applicationWillFinishLaunching, because the system reports the
// tap that launched Glint during launch. Taps go through a NoticeActivationRelay, which holds one that arrives before
// the alerts store subscribes. `activations()` only subscribes to the relay: it never touches the system centre.
import Foundation
import UserNotifications

public final class UserNoticeCenter: NSObject, UserNoticePosting, UNUserNotificationCenterDelegate, Sendable {
    private let relay = NoticeActivationRelay()

    public override init() {
        super.init()
    }

    /// The system centre, with this object as its delegate (set once, here or in `install()`).
    private var center: UNUserNotificationCenter {
        let center = UNUserNotificationCenter.current()
        if relay.markInstalled() { center.delegate = self }
        return center
    }

    public func install() {
        _ = center
    }

    public func authorization() async -> UserNoticeAuthorization {
        Self.authorization(await center.notificationSettings().authorizationStatus)
    }

    public func requestAuthorization() async -> UserNoticeAuthorization {
        let current = await authorization()
        guard current == .notDetermined else { return current }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        return granted ? .authorized : .denied
    }

    public func post(_ notice: UserNotice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.threadIdentifier = notice.kind.rawValue
        let request = UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)
        try? await center.add(request)
    }

    public func withdraw(_ kind: UserNoticeKind) async {
        center.removeDeliveredNotifications(withIdentifiers: [kind.rawValue])
        center.removePendingNotificationRequests(withIdentifiers: [kind.rawValue])
    }

    public func activations() -> AsyncStream<UserNoticeKind> {
        relay.subscribe()
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let kind = UserNoticeKind(rawValue: response.notification.request.identifier) else { return }
        deliver(kind)
    }

    /// A tap on the notice of `kind` (the delegate's didReceive, and tests: the system centre is never needed).
    func deliver(_ kind: UserNoticeKind) {
        relay.deliver(kind)
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    static func authorization(_ status: UNAuthorizationStatus) -> UserNoticeAuthorization {
        switch status {
        case .authorized, .provisional, .ephemeral: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }
}
