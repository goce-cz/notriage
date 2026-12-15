import Foundation
import UserNotifications
import NotriageCore

/// One banner, ready to post. Built by `Banner.make` (pure, covered by the self check).
struct Banner: Equatable {
    /// Stable per event (or for the count banner), so a repeated event replaces its banner instead of stacking.
    var identifier: String
    var title: String
    var subtitle: String
    var body: String
    /// The entry to focus on a click; nil for the count banner.
    var key: String?
    /// The tab to open on.
    var tab: TriageTab

    static let summaryIdentifier = "notriage.summary"
    static func identifier(for key: String) -> String { "notriage.event.\(key)" }

    /// Nothing for no events, a full banner for one, a count banner for two or more.
    static func make(_ events: [NotableEvent]) -> Banner? {
        guard let first = events.first else { return nil }
        if events.count == 1 {
            let title: String
            var body = first.ref
            switch first.kind {
            case .reviewRequest(let again):
                let who = first.actor ?? "Someone"
                title = again ? "\(who) re-requested your review" : "\(who) asked for your review"
            case .directMention:
                title = first.actor.map { "\($0) mentioned you" } ?? "You were mentioned"
                if let excerpt = first.excerpt { body += "\n" + excerpt }
            }
            return Banner(identifier: identifier(for: first.key), title: title, subtitle: first.title, body: body, key: first.key, tab: first.tab)
        }
        let requests = events.filter { if case .reviewRequest = $0.kind { return true }; return false }.count
        let mentions = events.count - requests
        func n(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let body: String
        if mentions == 0 { body = "\(events.count) new review requests" }
        else if requests == 0 { body = "\(events.count) new mentions" }
        else { body = "\(events.count) new events: \(n(requests, "review request")), \(n(mentions, "mention"))" }
        let tabs = Set(events.map(\.tab))
        let tab = TriageTab.allCases.first { tabs.contains($0) } ?? first.tab
        return Banner(identifier: summaryIdentifier, title: "Notriage", subtitle: "", body: body, key: nil, tab: tab)
    }

    /// The same banner (identifier, click target) with the model's text when given.
    static func make(_ events: [NotableEvent], ai: AIBanner?) -> Banner? {
        guard var b = make(events) else { return nil }
        if let ai {
            b.title = ai.title
            b.subtitle = ""
            b.body = ai.body
        }
        return b
    }
}

enum NotificationAuthorization: Equatable {
    case notDetermined, denied, allowed
}

/// The notification centre as Notifier needs it. Live: UNUserNotificationCenter; the self check uses a fake.
/// Completion handlers may run on any thread.
protocol BannerCenter: AnyObject {
    func authorization(_ done: @escaping (NotificationAuthorization) -> Void)
    func requestAuthorization(_ done: @escaping (Bool, String?) -> Void)
    func post(_ banner: Banner, _ done: @escaping (String?) -> Void)
}

/// Posts banners for new review requests and direct mentions, and routes clicks on them back to the app.
///
/// - The first successful load only sets the baseline; later loads compare against it (`notableEvents`). The baseline
///   is kept up to date while banners are off too, so turning them on does not announce old news.
/// - Banners off: nothing is posted and no permission is asked. Turning them on asks for permission (once the system
///   has an answer it does not ask again); launching with them on only reads the current permission.
/// - Without a bundle (the bare `.build/debug/NotriageApp`) there is no notification centre: a log line, nothing else.
/// - AI banner text (`aiBanners`): a sync with new events waits for the model's answer, at most `gate.timeout`, then
///   posts its text or the fixed wording, once (see `BannerGate`).
@MainActor
final class Notifier {
    private let center: BannerCenter?
    private let isDemo: Bool
    private(set) var enabled: Bool
    /// The model writes the banner text (`Settings.aiWritesBanners`).
    private(set) var aiBanners: Bool
    private(set) var gate: BannerGate
    /// The time, and "call this after so many seconds" (live: a main-actor task; the self check: a fake clock).
    var clock: () -> Date = Date.init
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, f in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
            f()
        }
    }
    private(set) var authorization: NotificationAuthorization?
    private(set) var baseline: NotableBaseline?
    /// What was posted last (for the self check and logs).
    private(set) var lastPosted: Banner?
    /// A click on a banner: the entry to focus (nil for the count banner) and the tab to open.
    var onOpen: (String?, TriageTab) -> Void = { _, _ in }
    /// Called whenever `status` may have changed.
    var onStatusChange: (String) -> Void = { _ in }

    init(center: BannerCenter?, enabled: Bool, demo: Bool, aiBanners: Bool = false, timeout: TimeInterval = 20) {
        self.center = center
        self.enabled = enabled
        self.isDemo = demo
        self.aiBanners = aiBanners
        self.gate = BannerGate(timeout: timeout)
        if center == nil && enabled && !demo { NSLog("Notriage: banners are on, but notifications need the app bundle (run build/Notriage.app)") }
        if enabled { readAuthorization() }
    }

    /// One short line for the settings window.
    var status: String {
        if isDemo { return "Not shown in demo mode" }
        guard center != nil else { return "Not available: run Notriage from its app bundle" }
        guard enabled else { return "Off" }
        switch authorization {
        case nil: return "Checking permission…"
        case .notDetermined?: return "Waiting for permission"
        case .denied?: return "Not allowed: turn on notifications for Notriage in System Settings > Notifications"
        case .allowed?: return "On"
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if !on { gate.drop() }
        if on, !isDemo, let center {
            center.requestAuthorization { granted, error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let error { NSLog("Notriage: notification permission request failed: %@", error) }
                        if !granted { NSLog("Notriage: notifications are not allowed for Notriage; banners stay quiet") }
                        self.readAuthorization()
                    }
                }
            }
        }
        onStatusChange(status)
    }

    private func readAuthorization() {
        guard !isDemo, let center else { return }
        center.authorization { auth in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.authorization = auth
                    self.onStatusChange(self.status)
                }
            }
        }
    }

    /// AI banner text turned on or off. Off while waiting: the fixed wording now.
    func setAIBanners(_ on: Bool) {
        guard on != aiBanners else { return }
        aiBanners = on
        if !on, let a = gate.flush() { perform([a]) }
    }

    /// Whether a banner would be posted at all now.
    private var canPost: Bool { enabled && !isDemo && center != nil && authorization != .denied }

    /// After every successful load: compute what is new and post at most one banner for it, now or (AI banner text)
    /// once the model answered or the time is up. Returns the events the model should write about ([] when nothing
    /// will be posted or the fixed wording is used).
    @discardableResult
    func loaded(_ data: PanelData, shown: [TriageTab: [Entry]]) -> [NotableEvent] {
        let (events, next) = notableEvents(previous: baseline, snapshot: data.snapshot, visible: shown, timelines: data.timelines)
        baseline = next
        guard canPost else { return [] }
        let wait = aiBanners
        perform(gate.synced(events, waitForAI: wait, now: clock()))
        return wait ? events : []
    }

    /// A generation ended (`result` nil: it failed), asked about the events with this signature.
    func aiAnswered(_ result: AIInsights?, asked: [String]) {
        if let a = gate.answered(result, asked: asked) { perform([a]) }
    }

    /// The deadline may have passed.
    func tick() {
        if let a = gate.tick(now: clock()) { perform([a]) }
    }

    private func perform(_ actions: [BannerGate.Action]) {
        for action in actions {
            switch action {
            case .wake(let at):
                after(at.timeIntervalSince(clock())) { [weak self] in self?.tick() }
            case .post(let events, let ai):
                guard canPost, let center, let banner = Banner.make(events, ai: ai) else { continue }
                lastPosted = banner
                if ai != nil { NSLog("Notriage: posting the AI-written banner") }
                center.post(banner) { error in
                    if let error { NSLog("Notriage: could not post a banner: %@", error) }
                }
            }
        }
    }

    /// A click on a banner (from the centre's delegate).
    func clicked(key: String?, tab: String?) {
        let t = tab.flatMap(TriageTab.init(rawValue:)) ?? .direct
        onOpen(key, t)
    }
}

// MARK: - The live centre

/// UNUserNotificationCenter behind `BannerCenter`, also its delegate: banners show while the app is frontmost, and
/// clicks go to `onClick`. Only create it when `Bundle.main.bundleIdentifier` is set: without a bundle
/// UNUserNotificationCenter.current() raises an exception.
final class LiveBannerCenter: NSObject, BannerCenter, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    /// Main thread: the clicked banner's entry key (nil for the count banner) and tab.
    var onClick: (String?, String?) -> Void = { _, _ in }

    /// Nil when the process is not running from an app bundle.
    static func make() -> LiveBannerCenter? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return LiveBannerCenter()
    }

    private override init() {
        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
    }

    func authorization(_ done: @escaping (NotificationAuthorization) -> Void) {
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined: done(.notDetermined)
            case .denied: done(.denied)
            default: done(.allowed)   // authorized, provisional, ephemeral
            }
        }
    }

    func requestAuthorization(_ done: @escaping (Bool, String?) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            done(granted, error.map { String(describing: $0) })
        }
    }

    func post(_ banner: Banner, _ done: @escaping (String?) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = banner.title
        content.subtitle = banner.subtitle
        content.body = banner.body
        content.sound = .default
        content.threadIdentifier = banner.key == nil ? "summary" : "event"
        var info: [String: String] = ["tab": banner.tab.rawValue]
        if let key = banner.key { info["key"] = key }
        content.userInfo = info
        let request = UNNotificationRequest(identifier: banner.identifier, content: content, trigger: nil)
        center.add(request) { error in done(error.map { String(describing: $0) }) }
    }

    // Banners also while Notriage is the active app (it is an accessory app, so this is rare, but the panel can be key).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let key = info["key"] as? String
        let tab = info["tab"] as? String
        let isOpen = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            if isOpen { self.onClick(key, tab) }
            completionHandler()
        }
    }
}

// MARK: - `--notification-status`

/// Prints whether this process can use notifications and what the system allows, without asking for anything.
enum NotificationProbe {
    static func run() -> Int32 {
        guard let id = Bundle.main.bundleIdentifier else {
            print("notifications: not available (no bundle identifier; run build/Notriage.app/Contents/MacOS/Notriage)")
            return 1
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var line = ""
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let status: String
            switch s.authorizationStatus {
            case .notDetermined: status = "not determined (never asked)"
            case .denied: status = "denied"
            case .authorized: status = "authorized"
            case .provisional: status = "provisional"
            default: status = "other (\(s.authorizationStatus.rawValue))"
            }
            line = "notifications for \(id): \(status); alert style \(s.alertStyle.rawValue), alerts \(s.alertSetting.rawValue), sound \(s.soundSetting.rawValue)"
            done.signal()
        }
        if done.wait(timeout: .now() + 10) == .timedOut { print("notifications: no answer from the notification centre"); return 2 }
        print(line)
        return 0
    }
}
