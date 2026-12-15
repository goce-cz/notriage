import Foundation
import NotriageCore

/// A notification centre that records instead of posting.
final class FakeBannerCenter: BannerCenter {
    var auth: NotificationAuthorization = .notDetermined
    var grant = true
    var requests = 0
    var posted: [Banner] = []
    func authorization(_ done: @escaping (NotificationAuthorization) -> Void) { done(auth) }
    func requestAuthorization(_ done: @escaping (Bool, String?) -> Void) {
        requests += 1
        auth = grant ? .allowed : .denied
        done(grant, nil)
    }
    func post(_ banner: Banner, _ done: @escaping (String?) -> Void) { posted.append(banner); done(nil) }
}

extension SelfCheck {
    static func notifierChecks() {
        bannerTexts()
        notifierFlow()
        bannerClick()
    }

    private static func event(_ kind: NotableEvent.Kind, _ n: Int, actor: String? = "mkral", tab: TriageTab = .direct, excerpt: String? = nil) -> NotableEvent {
        NotableEvent(kind: kind, key: itemKey(repo: "acme/api", number: n), at: Date(timeIntervalSince1970: 0), actor: actor,
                     title: "Retry webhooks", repo: "acme/api", number: n, url: "u", tab: tab, excerpt: excerpt)
    }

    private static func bannerTexts() {
        check(Banner.make([]) == nil, "banner: none for no events")
        let ask = Banner.make([event(.reviewRequest(isReRequest: false), 12)])
        check(ask?.title == "mkral asked for your review" && ask?.subtitle == "Retry webhooks" && ask?.body == "acme/api #12"
              && ask?.identifier == "notriage.event.acme/api#12" && ask?.key == "acme/api#12" && ask?.tab == .direct, "banner: review request")
        check(Banner.make([event(.reviewRequest(isReRequest: true), 12)])?.title == "mkral re-requested your review", "banner: re-request")
        let m = Banner.make([event(.directMention, 7, actor: "lhorak", tab: .mention, excerpt: "@you can you look at the retry?")])
        check(m?.title == "lhorak mentioned you" && m?.body == "acme/api #7\n@you can you look at the retry?" && m?.tab == .mention, "banner: mention with excerpt")
        let bare = Banner.make([event(.directMention, 7, actor: nil, tab: .mine)])
        check(bare?.title == "You were mentioned" && bare?.body == "acme/api #7", "banner: mention without its comment")
        let two = Banner.make([event(.directMention, 7, tab: .mention), event(.reviewRequest(isReRequest: false), 12, tab: .direct),
                               event(.directMention, 8, tab: .mine), event(.directMention, 9, tab: .mention)])
        check(two?.title == "Notriage" && two?.body == "4 new events: 1 review request, 3 mentions" && two?.key == nil
              && two?.tab == .direct && two?.identifier == Banner.summaryIdentifier, "banner: count, opens the first tab with a new entry")
        check(Banner.make([event(.reviewRequest(isReRequest: false), 1), event(.reviewRequest(isReRequest: true), 2)])?.body == "2 new review requests",
              "banner: count of requests only")
        check(Banner.make([event(.directMention, 1, tab: .mention), event(.directMention, 2, tab: .mention)])?.body == "2 new mentions"
              && Banner.make([event(.directMention, 1, tab: .mention), event(.directMention, 2, tab: .mention)])?.tab == .mention,
              "banner: count of mentions only")
    }

    /// Demo data with one more review request for "you", requested after everything else.
    private static func withNewRequest(_ data: PanelData) -> PanelData {
        var d = data
        let at = d.snapshot.fetchedAt.addingTimeInterval(60)
        d.snapshot.items.append(Item(repo: "acme/api", number: 999, title: "Brand new", url: "https://github.com/acme/api/pull/999",
                                     author: "mkral", updatedAt: at, requestedUsers: [DemoData.viewer],
                                     reviewRequests: [ReviewRequest(user: DemoData.viewer, at: at)]))
        return d
    }

    private static func notifierFlow() {
        // Off: nothing asked, nothing posted, baseline kept.
        let fake = FakeBannerCenter()
        let n = Notifier(center: fake, enabled: false, demo: false)
        let model = DemoData.makeModel()
        model.onLoaded = { data, shown in n.loaded(data, shown: shown) }
        model.apply(DemoData.panelData)
        check(n.baseline != nil && fake.posted.isEmpty && fake.requests == 0 && n.status == "Off", "notifier off: baseline only, no permission asked")
        model.apply(withNewRequest(DemoData.panelData))
        check(fake.posted.isEmpty, "notifier off: nothing posted")

        // Turning on asks; the next new event posts; an unchanged sync does not.
        var statuses: [String] = []
        n.onStatusChange = { statuses.append($0) }
        n.setEnabled(true)
        check(fake.requests == 1, "turning banners on asks for permission")
        let fresh = Notifier(center: fake, enabled: true, demo: false)
        check(fake.requests == 1, "launching with banners on does not ask")
        let m2 = DemoData.makeModel()
        m2.onLoaded = { data, shown in fresh.loaded(data, shown: shown) }
        m2.apply(DemoData.panelData)
        check(fake.posted.isEmpty, "first sync after launch is silent")
        m2.apply(DemoData.panelData)
        check(fake.posted.isEmpty, "unchanged sync is silent")
        m2.apply(withNewRequest(DemoData.panelData))
        check(fake.posted.count == 1 && fake.posted.last?.title == "mkral asked for your review" && fake.posted.last?.subtitle == "Brand new",
              "a new review request posts one banner")
        m2.apply(withNewRequest(DemoData.panelData))
        check(fake.posted.count == 1, "the same request again posts nothing")

        // Denied: quiet, and the status says so.
        let denied = FakeBannerCenter()
        denied.grant = false
        let d = Notifier(center: denied, enabled: false, demo: false)
        d.setEnabled(true)
        let m3 = DemoData.makeModel()
        m3.onLoaded = { data, shown in d.loaded(data, shown: shown) }
        m3.apply(DemoData.panelData)
        m3.apply(withNewRequest(DemoData.panelData))
        // Authorization is read back asynchronously on the main queue; the self check runs before it, so check the request.
        check(denied.requests == 1, "denied: permission was asked once")

        // No bundle / demo: no centre, no crash, a status line.
        let none = Notifier(center: nil, enabled: true, demo: false)
        none.loaded(withNewRequest(DemoData.panelData), shown: [:])
        check(none.status.hasPrefix("Not available"), "without a bundle: not available")
        let demo = Notifier(center: fake, enabled: true, demo: true)
        let before = fake.posted.count
        let m4 = DemoData.makeModel()
        m4.onLoaded = { data, shown in demo.loaded(data, shown: shown) }
        m4.apply(DemoData.panelData)
        m4.apply(withNewRequest(DemoData.panelData))
        check(fake.posted.count == before && demo.status == "Not shown in demo mode", "demo: never posts")
        check(LiveBannerCenter.make() == nil || Bundle.main.bundleIdentifier != nil, "live centre only with a bundle")
    }

    private static func bannerClick() {
        let model = DemoData.makeModel()
        model.apply(withNewRequest(DemoData.panelData))
        model.panelDidOpen()
        model.selectTab(.mine)
        check(model.focusEntry("acme/api#999", tab: .direct) && model.ui.tab == .direct && model.ui.selected == "acme/api#999",
              "banner click: the panel focuses the entry in its tab")
        model.selectTab(.mine)
        check(model.focusEntry("acme/api#999", tab: .mention) && model.ui.tab == .direct, "banner click: finds the entry in another tab")
        check(!model.focusEntry("gone/x#1", tab: .direct) && model.ui.tab == .direct, "banner click: entry gone, opens the tab")
        check(!model.focusEntry(nil, tab: .mine) && model.ui.tab == .mine, "count banner: opens its tab")
    }
}
