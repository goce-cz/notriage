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
        aiBannerGate()
        aiBannerFlow()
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

    /// A notifier with AI banner text on a fake clock: timers are recorded, never run; time moves only when told.
    private final class FakeTime {
        var now = Date(timeIntervalSince1970: 1_000_000)
        var wakes: [Date] = []
    }

    private static func aiNotifier(_ fake: FakeBannerCenter, ai: Bool = true, demo: Bool = false) -> (Notifier, FakeTime) {
        fake.auth = .allowed
        let time = FakeTime()
        let n = Notifier(center: fake, enabled: true, demo: demo, aiBanners: ai, timeout: 20)
        n.clock = { time.now }
        n.after = { delay, _ in time.wakes.append(time.now.addingTimeInterval(delay)) }
        return (n, time)
    }

    /// The pure gate, then the notifier around it: wait for the model, its text or the fixed wording, never twice.
    private static func aiBannerGate() {
        let e1 = [event(.reviewRequest(isReRequest: true), 12)]
        let e2 = [event(.directMention, 7, actor: "lhorak", tab: .mention), event(.reviewRequest(isReRequest: false), 12)]
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let ai = AIBanner(title: "Re-review mkral's retry fix", body: "He addressed both points.")
        func answer(_ events: [NotableEvent], at: Date = t0.addingTimeInterval(5), banner: AIBanner? = ai) -> AIInsights {
            AIInsights(generatedAt: at, banner: banner, bannerFor: bannerSignature(events))
        }
        check(bannerSignature(e2) == bannerSignature(e2.reversed()) && bannerSignature(e1) != bannerSignature(e2), "gate: the event set is order-free and exact")

        var g = BannerGate(timeout: 20)
        check(g.synced([], waitForAI: true, now: t0).isEmpty && g.pending == nil, "gate: no events, nothing")
        check(g.synced(e1, waitForAI: false, now: t0) == [.post(e1, nil)] && g.pending == nil, "gate: AI text off, the fixed wording at once")
        check(g.synced(e1, waitForAI: true, now: t0) == [.wake(at: t0.addingTimeInterval(20))], "gate: AI text on, waits 20 s")
        check(g.tick(now: t0.addingTimeInterval(19)) == nil, "gate: not before the deadline")
        check(g.answered(answer(e2), asked: bannerSignature(e2)) == nil, "gate: an answer about other events is ignored")
        check(g.answered(answer(e1), asked: bannerSignature(e1)) == .post(e1, ai), "gate: a matching answer posts its text")
        check(g.answered(answer(e1), asked: bannerSignature(e1)) == nil && g.tick(now: t0.addingTimeInterval(60)) == nil, "gate: never twice")

        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.tick(now: t0.addingTimeInterval(20)) == .post(e1, nil), "gate: the deadline posts the fixed wording")
        check(g.answered(answer(e1), asked: bannerSignature(e1)) == nil, "gate: a late answer is ignored")

        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.answered(answer(e1, banner: nil), asked: bannerSignature(e1)) == .post(e1, nil), "gate: an answer without a banner, the fixed wording now")
        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.answered(nil, asked: bannerSignature(e1)) == .post(e1, nil), "gate: a failure, the fixed wording now")
        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.answered(answer(e1, at: t0.addingTimeInterval(-60)), asked: bannerSignature(e1)) == .post(e1, nil),
              "gate: a result made before the sync (cached) never posts its banner")
        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.answered(AIInsights(generatedAt: t0.addingTimeInterval(5), banner: ai, bannerFor: bannerSignature(e2)), asked: bannerSignature(e1)) == .post(e1, nil),
              "gate: a banner written for other events is not used")
        _ = g.synced(e1, waitForAI: true, now: t0)
        check(g.synced(e2, waitForAI: true, now: t0.addingTimeInterval(3)) == [.post(e1, nil), .wake(at: t0.addingTimeInterval(23))],
              "gate: newer events while waiting: the older ones get the fixed wording first")
        check(g.flush() == .post(e2, nil) && g.flush() == nil, "gate: flush posts the waiting one once")
        _ = g.synced(e1, waitForAI: true, now: t0)
        g.drop()
        check(g.pending == nil && g.tick(now: t0.addingTimeInterval(99)) == nil, "gate: drop posts nothing")

        let built = Banner.make(e2, ai: ai)
        check(built?.title == ai.title && built?.body == ai.body && built?.subtitle == "" && built?.identifier == Banner.summaryIdentifier
              && built?.key == nil && built?.tab == .direct, "AI banner: the model's text, today's identifier and click target (several)")
        let one = Banner.make(e1, ai: ai)
        check(one?.identifier == Banner.identifier(for: "acme/api#12") && one?.key == "acme/api#12" && one?.title == ai.title,
              "AI banner: one event keeps its entry as the click target")
        check(Banner.make(e1, ai: nil) == Banner.make(e1), "no AI text: exactly today's banner")
    }

    /// The whole path with a demo model: the sync's new events go into the request, the answer posts the banner.
    private static func aiBannerFlow() {
        var settings = DemoData.aiSettings
        settings.notifications.bannersEnabled = true
        check(settings.aiWritesBanners && settings.ai.bannerText, "AI banner text is on by default with AI and banners on")

        func setUp(_ settings: Settings, ai: Bool = true) -> (PanelModel, Notifier, FakeBannerCenter, FakeTime, () -> [(AIInput, InsightsRequest)]) {
            let fake = FakeBannerCenter()
            let (n, time) = aiNotifier(fake, ai: ai)
            let m = DemoData.makeModel(settings: settings, insights: UncachedInsightsSource(base: DemoInsightsSource()))
            var started: [(AIInput, InsightsRequest)] = []
            m.startGeneration = { input, r in started.append((input, r)) }
            m.onLoaded = { data, shown in n.loaded(data, shown: shown) }
            m.onInsightsAnswer = { result, asked in n.aiAnswered(result, asked: asked) }
            m.apply(DemoData.panelData)
            if let r = started.last { m.receiveInsights(.success(DemoData.insights), for: r.1) }
            return (m, n, fake, time, { started })
        }

        // In time: the model's banner.
        var (m, n, fake, time, started) = setUp(settings)
        check(started().count == 1 && started()[0].0.bannerEvents == [] && started()[0].1.asked.isEmpty && fake.posted.isEmpty,
              "AI banner: the first sync asks with an empty event list, posts nothing")
        m.apply(withNewRequest(DemoData.panelData))
        check(started().count == 2, "AI banner: a sync with a new event asks the model")
        let (input, request) = started()[1]
        check(input.bannerEvents?.map(\.key) == ["acme/api#999"] && request.asked == bannerSignature(input.bannerEvents ?? []) && !request.asked.isEmpty,
              "AI banner: the new event is in the input and the request")
        check(fake.posted.isEmpty && time.wakes == [time.now.addingTimeInterval(20)], "AI banner: nothing posted yet, a wake in 20 s")
        let text = AIBanner(title: "Review mkral's brand new PR", body: "Asked a minute ago.")
        time.now = time.now.addingTimeInterval(4)
        m.receiveInsights(.success(AIInsights(generatedAt: time.now, banner: text, bannerFor: request.asked)), for: request)
        check(fake.posted.count == 1 && fake.posted[0].title == text.title && fake.posted[0].body == text.body
              && fake.posted[0].key == "acme/api#999" && fake.posted[0].tab == .direct, "AI banner: the answer in time posts its text")
        time.now = time.now.addingTimeInterval(30)
        n.tick()
        m.receiveInsights(.success(AIInsights(generatedAt: time.now, banner: text, bannerFor: request.asked)), for: request)
        check(fake.posted.count == 1, "AI banner: the deadline and a second answer post nothing more")

        // Too late: the fixed wording, then the answer is ignored.
        (m, n, fake, time, started) = setUp(settings)
        m.apply(withNewRequest(DemoData.panelData))
        let late = started()[1].1
        time.now = time.now.addingTimeInterval(20)
        n.tick()
        check(fake.posted.count == 1 && fake.posted[0].title == "mkral asked for your review", "AI banner: no answer in 20 s, today's banner")
        m.receiveInsights(.success(AIInsights(generatedAt: time.now, banner: text, bannerFor: late.asked)), for: late)
        check(fake.posted.count == 1, "AI banner: the late answer is ignored")

        // Failure: the fixed wording at once.
        (m, n, fake, time, started) = setUp(settings)
        m.apply(withNewRequest(DemoData.panelData))
        m.receiveInsights(.failure(FailingInsightsSource.Failure(description: "boom")), for: started()[1].1)
        check(fake.posted.count == 1 && fake.posted[0].title == "mkral asked for your review", "AI banner: a failed generation, today's banner at once")

        // Feature off (switch off, or AI off): today's banner at once, no events sent to the model.
        var off = settings
        off.ai.bannerText = false
        (m, n, fake, time, started) = setUp(off, ai: off.aiWritesBanners)
        m.apply(withNewRequest(DemoData.panelData))
        check(fake.posted.count == 1 && fake.posted[0].title == "mkral asked for your review" && started().last?.0.bannerEvents == nil
              && started().last?.1.asked == [], "AI banner switch off: today's banner at once, no banner task")
        var noAI = settings
        noAI.ai.provider = .off
        check(!noAI.aiWritesBanners && !SettingsUI.aiBannerTextEnabled(noAI), "AI off: no banner text, the switch is disabled")
        var noBanners = settings
        noBanners.notifications.bannersEnabled = false
        check(!noBanners.aiWritesBanners && !SettingsUI.aiBannerTextEnabled(noBanners) && SettingsUI.aiBannerTextEnabled(settings),
              "banners off: no banner text, the switch is disabled")

        // Turned off while waiting: today's banner at once.
        (m, n, fake, time, started) = setUp(settings)
        m.apply(withNewRequest(DemoData.panelData))
        n.setAIBanners(false)
        check(fake.posted.count == 1 && fake.posted[0].title == "mkral asked for your review", "AI banner text turned off while waiting: today's banner")

        // Demo never posts.
        let demoFake = FakeBannerCenter()
        let (demo, _) = aiNotifier(demoFake, demo: true)
        let dm = DemoData.makeModel(settings: settings)
        dm.onLoaded = { data, shown in demo.loaded(data, shown: shown) }
        dm.apply(DemoData.panelData)
        dm.apply(withNewRequest(DemoData.panelData))
        demo.aiAnswered(nil, asked: [])
        demo.tick()
        check(demoFake.posted.isEmpty, "AI banner: demo never posts")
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
