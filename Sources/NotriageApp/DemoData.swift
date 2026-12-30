import Foundation
import NotriageCore

/// Built-in sample data mirroring the design mock's ITEMS, so the panel can be developed and rendered without network.
/// Times are relative to `DemoData.now` (today 13:10), so labels such as "10:05" and "Mon 16:40" come out as in the mock.
struct DemoDataSource: PanelDataSource {
    func load() throws -> PanelData { DemoData.panelData }
}

enum DemoData {
    static let viewer = "you"

    /// The demo clock: today at 13:10.
    static let now: Date = {
        let cal = Calendar.current
        return cal.date(bySettingHour: 13, minute: 10, second: 0, of: Date()) ?? Date()
    }()

    /// `daysAgo` days before today at "HH:mm".
    static func at(_ daysAgo: Int, _ time: String) -> Date {
        let cal = Calendar.current
        let parts = time.split(separator: ":").compactMap { Int($0) }
        let day = cal.date(byAdding: .day, value: -daysAgo, to: cal.startOfDay(for: now)) ?? now
        return cal.date(bySettingHour: parts.first ?? 0, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: day) ?? day
    }

    private static func url(_ repo: String, _ n: Int, pr: Bool = true) -> String { "https://github.com/\(repo)/\(pr ? "pull" : "issues")/\(n)" }

    static var panelData: PanelData { PanelData(snapshot: snapshot, timelines: timelines) }

    static var snapshot: Snapshot {
        let platform = TeamRef(org: "acme", slug: "platform"), frontend = TeamRef(org: "acme", slug: "frontend")
        let items: [Item] = [
            // Asked of you
            Item(repo: "acme/web", number: 1482, title: "Migrate checkout form to server actions", url: url("acme/web", 1482), author: "mkral",
                 updatedAt: at(0, "12:43"), requestedUsers: [viewer],
                 reviewRequests: [ReviewRequest(user: viewer, at: at(2, "10:00")), ReviewRequest(user: viewer, at: at(0, "12:43"))],
                 reviews: [Review(author: viewer, state: .commented, submittedAt: at(1, "16:30"))]),
            Item(repo: "acme/api", number: 902, title: "Rate-limit the token refresh endpoint", url: url("acme/api", 902), author: "tnovak",
                 updatedAt: at(0, "11:58"), checks: .success, requestedUsers: [viewer], reviewRequests: [ReviewRequest(user: viewer, at: at(1, "11:02"))]),
            // Team
            Item(repo: "acme/infra", number: 317, title: "Bump Postgres to 17.2 in staging", url: url("acme/infra", 317), author: "jsoukup",
                 updatedAt: at(0, "08:10"), requestedTeams: [platform], reviewRequests: [ReviewRequest(team: platform, at: at(0, "08:10"))]),
            Item(repo: "acme/web", number: 1490, title: "Fix flaky date-picker test", url: url("acme/web", 1490), author: "pvesela",
                 updatedAt: at(0, "12:30"), requestedTeams: [frontend], reviewRequests: [ReviewRequest(team: frontend, at: at(0, "12:30"))]),
            Item(repo: "acme/api", number: 911, title: "Split the invoice worker into two queues", url: url("acme/api", 911), author: "dkovar",
                 updatedAt: at(1, "17:45"), checks: .success, requestedTeams: [platform], reviewRequests: [ReviewRequest(team: platform, at: at(1, "15:20"))]),
            // Team: a stack of three pull requests (one "Start here" line covers all three, bottom first).
            Item(repo: "acme/web", number: 1506, title: "Extract checkout validation into a hook", url: url("acme/web", 1506), author: "mkral",
                 updatedAt: at(0, "09:40"), checks: .success, requestedTeams: [frontend], reviewRequests: [ReviewRequest(team: frontend, at: at(0, "09:40"))]),
            Item(repo: "acme/web", number: 1507, title: "Share the validation hook with the address form", url: url("acme/web", 1507), author: "mkral",
                 updatedAt: at(0, "09:42"), checks: .success, requestedTeams: [frontend], reviewRequests: [ReviewRequest(team: frontend, at: at(0, "09:42"))]),
            Item(repo: "acme/web", number: 1508, title: "Remove the old checkout validators", url: url("acme/web", 1508), author: "mkral",
                 updatedAt: at(0, "09:45"), checks: .success, requestedTeams: [frontend], reviewRequests: [ReviewRequest(team: frontend, at: at(0, "09:45"))]),
            // Set aside by the demo insights (see `insights`): they are in the tabs when AI is off.
            Item(repo: "acme/web", number: 1444, title: "Bump eslint from 9.14 to 9.15", url: url("acme/web", 1444), author: "dependabot",
                 updatedAt: at(0, "07:55"), checks: .success, requestedTeams: [frontend], reviewRequests: [ReviewRequest(team: frontend, at: at(3, "07:00"))]),
            Item(repo: "acme/api", number: 870, title: "Refactor billing retries", url: url("acme/api", 870), author: "dkovar",
                 updatedAt: at(0, "06:30"), assignees: [viewer], reviewDecision: .approved, checks: .success,
                 reviews: [Review(author: viewer, state: .approved, submittedAt: at(1, "14:00"))]),
            // Reviewed: the conversation went on since your review.
            Item(repo: "acme/api", number: 905, title: "Cache exchange rates for an hour", url: url("acme/api", 905), author: "tnovak",
                 updatedAt: at(0, "11:45"), reviewDecision: .changesRequested, checks: .success,
                 reviews: [Review(author: viewer, state: .changesRequested, submittedAt: at(1, "15:10")),
                           Review(author: "lhorak", state: .commented, submittedAt: at(0, "11:32"))]),
            Item(repo: "acme/web", number: 1469, title: "Keyboard navigation in the order table", url: url("acme/web", 1469), author: "pvesela",
                 updatedAt: at(0, "10:35"), reviewDecision: .approved, checks: .success,
                 reviews: [Review(author: viewer, state: .approved, submittedAt: at(1, "13:20"))]),
            // Your PRs
            Item(repo: "acme/api", number: 897, title: "Idempotency keys for payment webhooks", url: url("acme/api", 897), author: viewer,
                 updatedAt: at(0, "12:07"), reviewDecision: .changesRequested, checks: .success, mergeable: true,
                 reviews: [Review(author: "lhorak", state: .changesRequested, submittedAt: at(0, "12:07"))],
                 threads: [ReviewThread(isResolved: false, lastCommentAuthor: "lhorak"), ReviewThread(isResolved: false, lastCommentAuthor: "lhorak")]),
            Item(repo: "acme/web", number: 1475, title: "Dark-mode tokens for charts", url: url("acme/web", 1475), author: viewer,
                 updatedAt: at(0, "12:15"), checks: .failure),
            Item(repo: "acme/api", number: 889, title: "Drop the legacy v1 sessions table", url: url("acme/api", 889), author: viewer,
                 updatedAt: at(0, "10:20"), reviewDecision: .approved, checks: .success, mergeable: true,
                 reviews: [Review(author: "tnovak", state: .approved, submittedAt: at(1, "18:02")), Review(author: "dkovar", state: .approved, submittedAt: at(0, "10:20"))]),
            // Assigned
            Item(repo: "acme/api", number: 861, title: "Webhook retries double-charge on timeout", url: url("acme/api", 861, pr: false), author: "ebartos",
                 isPullRequest: false, updatedAt: at(1, "10:12"), assignees: [viewer]),
            Item(repo: "acme/web", number: 1501, title: "Move feature flags to the config service", url: url("acme/web", 1501), author: "pvesela",
                 updatedAt: at(0, "11:20"), assignees: [viewer]),
        ]
        let mentions = [
            Mention(repo: "acme/docs", number: 212, title: "Document the data retention defaults", url: url("acme/docs", 212, pr: false),
                    isDirect: true, author: "rsvoboda", updatedAt: at(0, "08:20")),
            Mention(repo: "acme/infra", number: 320, title: "Rotate staging database credentials", url: url("acme/infra", 320, pr: false),
                    isDirect: false, author: "jsoukup", updatedAt: at(1, "15:40")),
            Mention(repo: "acme/infra", number: 298, title: "Terraform plan drift report", url: url("acme/infra", 298, pr: false),
                    isDirect: false, author: "drift-bot", updatedAt: at(0, "07:00")),
            Mention(repo: "acme/web", number: 1431, title: "Storybook upgrade", url: url("acme/web", 1431),
                    isDirect: true, author: "pvesela", updatedAt: at(0, "10:50")),
            Mention(repo: "acme/docs", number: 205, title: "Fix typos in onboarding", url: url("acme/docs", 205),
                    isDirect: true, author: "rsvoboda", updatedAt: at(1, "12:00")),
        ]
        let members = [platform.key: [viewer, "jsoukup", "lhorak"], frontend.key: [viewer, "pvesela", "mkral"]]
        return Snapshot(viewer: viewer, items: items, mentions: mentions, teamMembers: members, fetchedAt: now)
    }

    /// The demo's starting state. Two entries were marked done before and came back with new activity, so their
    /// timelines split at the done ("New since Mon 16:40" as in the mock, and one with a single earlier event);
    /// every other entry was never marked done and shows its whole history.
    static var states: [ItemState] {
        [
            ItemState(key: "acme/web#1482", doneAt: at(1, "16:40")),
            ItemState(key: "acme/api#897", doneAt: at(0, "09:00")),
        ]
    }

    private static func ev(_ id: String, _ kind: TimelineKind, _ actor: String, _ d: Int, _ t: String, body: String? = nil, detail: String? = nil,
                           place: CommentPlace? = nil, thread: CommentThread? = nil, isBot: Bool? = nil) -> TimelineEvent {
        TimelineEvent(id: id, kind: kind, actor: actor, at: at(d, t), body: body, detail: detail, place: place, thread: thread, isBot: isBot)
    }

    static var timelines: [String: [TimelineEvent]] {
        [
            "acme/web#1482": [
                ev("a0", .reviewRequested, "mkral", 2, "10:00", detail: "you"),
                ev("a1", .comment, viewer, 1, "16:30", body: "Two things: the retry should not live in the component, and a 409 must not reset the form."),
                ev("a2", .pushed, "mkral", 0, "12:35", detail: "2 commits"),
                ev("a3", .comment, "mkral", 0, "12:42", body: """
                    > Two things: the retry should not live in the component, and a 409 must not reset the form.

                    Addressed both points. The retry logic moved into `useSubmit`, and the form **no longer resets** on a 409:

                    ```ts
                    if (res.status === 409) {
                      setError("Someone else saved first. Reload to see their changes.");
                      return; // keep the user's input
                    }
                    ```

                    - [x] move retry into `useSubmit`
                    - [x] keep input on 409
                    - [ ] e2e test for the conflict path, see [the flaky one](https://github.com/acme/web/pull/1490)
                    """),
                ev("a3b", .comment, "netlify", 0, "12:42", body: cleanMarkdownBody(demoBotComment)),
                ev("a4", .reviewRequested, "mkral", 0, "12:43", detail: "you"),
            ],
            "acme/api#902": [
                ev("b1", .reviewRequested, "tnovak", 1, "11:02", detail: "you"),
                ev("b2", .comment, "dkovar", 1, "11:20", body: "Should the limit be per user or per refresh token? Per token lets one user with many devices through."),
                ev("b3", .comment, "tnovak", 1, "11:41", body: "Per token. A user with five devices should not be throttled by one of them."),
                ev("b4", .pushed, "tnovak", 1, "12:10", detail: "1 commit"),
                ev("b5", .ciPassed, "ghost", 1, "12:18"),
                ev("b6", .comment, "dkovar", 1, "14:30", body: "What default do we ship? 10 a minute looks tight for mobile on a bad network."),
                ev("b7", .comment, "lhorak", 1, "15:05", body: "Mobile retries at most 3 times a minute, so 10 is fine."),
                ev("b8", .comment, "dkovar", 1, "15:12", body: "OK, 10 a minute then."),
                ev("b9", .pushed, "tnovak", 1, "16:40", detail: "2 commits"),
                ev("b10", .ciFailed, "ghost", 1, "16:52", detail: "rate-limit.spec.ts"),
                ev("b11", .pushed, "tnovak", 0, "11:35", detail: "1 commit"),
                ev("b12", .ciPassed, "ghost", 0, "11:50"),
                ev("b13", .comment, "tnovak", 0, "11:58", body: "@you should the TTL come from config, or is a constant fine for now?"),
            ],
            "acme/infra#317": [ev("c1", .reviewRequested, "jsoukup", 0, "08:10", detail: "@acme/platform")],
            "acme/web#1490": [ev("d1", .reviewRequested, "pvesela", 0, "12:30", detail: "@acme/frontend")],
            "acme/api#911": [
                ev("c2a", .reviewRequested, "dkovar", 1, "15:20", detail: "@acme/platform"),
                ev("c2b", .pushed, "dkovar", 1, "17:30", detail: "3 commits"),
                ev("c2c", .ciPassed, "ghost", 1, "17:45"),
            ],
            "acme/api#905": [
                ev("r1", .comment, viewer, 1, "15:10", body: "What happens when the provider is down as the hour runs out? I would serve the old rate for a while.",
                   place: .threadStart),
                ev("r2", .changesRequested, viewer, 1, "15:10"),
                ev("r3", .comment, "lhorak", 0, "11:32", body: "Agreed. Finance is fine with a rate up to a day old, as long as we log it.",
                   place: .threadReply, thread: CommentThread(id: "r1", startedBy: viewer)),
                ev("r4", .pushed, "tnovak", 0, "11:40", detail: "1 commit"),
                ev("r5", .ciPassed, "ghost", 0, "11:45"),
            ],
            "acme/web#1469": [
                ev("q1", .approved, viewer, 1, "13:20"),
                ev("q2", .comment, "netlify", 1, "13:31", body: "Deploy preview is ready.", place: .conversation, isBot: true),
                ev("q3", .comment, "pvesela", 0, "10:12", body: "Before I merge: should Home and End jump to the first and last row, or to the first and last cell?",
                   place: .conversation),
                ev("q4", .comment, "mkral", 0, "10:35", body: "First and last cell, with Cmd for the row. That is how spreadsheets do it.", place: .conversation),
            ],
            "acme/api#897": [
                ev("e0", .pushed, viewer, 1, "18:00", detail: "1 commit"),
                ev("e1", .comment, "lhorak", 0, "12:05", body: "The key should include the provider event id, otherwise two different events inside one second collide."),
                ev("e2", .comment, "lhorak", 0, "12:07", body: """
                    ### Two blockers
                    1. Can this TTL come from config? *24h* is too short for the bank transfers.
                    2. ~~Drop the index~~ Keep the index, but make it partial:
                       ```sql
                       CREATE INDEX CONCURRENTLY idem_keys_live ON idempotency_keys (key) WHERE expires_at > now();
                       ```
                    """),
                ev("e3", .changesRequested, "lhorak", 0, "12:07"),
            ],
            "acme/web#1475": [
                ev("f0", .pushed, viewer, 0, "11:10", detail: "1 commit"),
                ev("f0b", .pushed, viewer, 0, "11:32", detail: "2 commits"),
                ev("f0c", .reviewRequested, viewer, 0, "11:33", detail: "mkral"),
                ev("f1", .ciFailed, "ghost", 0, "12:15", detail: "e2e/checkout.spec.ts"),
            ],
            "acme/api#889": [
                ev("g1", .approved, "tnovak", 1, "18:02"),
                ev("g2", .comment, "dkovar", 0, "10:20", body: "Approved. Checked the dashboards, nothing has read v1 since October."),
                ev("g3", .approved, "dkovar", 0, "10:20"),
            ],
            "acme/api#861": [
                ev("h1", .comment, "ebartos", 1, "09:45", body: "Two more customers hit this over the weekend. Is it covered by #897?"),
                // Two of your own comments in a row: one quiet "You commented · 2" line by default.
                ev("h2", .comment, viewer, 1, "10:10", body: "Not by #897: that one only stops duplicates inside one second."),
                ev("h3", .comment, viewer, 1, "10:12", body: "I'll take it once #897 lands."),
            ],
            "acme/web#1501": [
                ev("j1", .comment, "pvesela", 0, "11:20", body: "Assigning this to you since you wrote the flags module. No rush, but it blocks the cleanup in January."),
            ],
            "acme/docs#212": [
                ev("i1", .comment, "rsvoboda", 0, "08:20", body: "@you can you confirm the default is 90 days and not 30?"),
            ],
            "acme/web#1506": [ev("s1", .reviewRequested, "mkral", 0, "09:40", detail: "@acme/frontend")],
            "acme/web#1507": [ev("s2", .reviewRequested, "mkral", 0, "09:42", detail: "@acme/frontend")],
            "acme/web#1508": [ev("s3", .reviewRequested, "mkral", 0, "09:45", detail: "@acme/frontend")],
            "acme/web#1444": [ev("l1", .pushed, "dependabot", 0, "07:55", detail: "force-pushed")],
            "acme/api#870": [ev("l2", .ciPassed, "ghost", 0, "06:30")],
            "acme/infra#298": [ev("l3", .comment, "drift-bot", 0, "07:00", body: "No drift detected in 14 workspaces. cc @acme/platform")],
            "acme/web#1431": [ev("l4", .comment, "pvesela", 0, "10:50", body: "Thanks @you, merged with your suggestion.")],
            "acme/docs#205": [ev("l5", .comment, "rsvoboda", 1, "12:00", body: "Typos only. Thanks to @you for the original guide.")],
            "acme/infra#320": [
                ev("k1", .comment, "jsoukup", 1, "15:40", body: "@acme/platform heads-up: staging credentials rotate on Thursday at 10:00. Anything that caches them needs a restart."),
            ],
        ]
    }

    /// What a model might say about the demo data, as in the mock's SUMMARY and LOW: three "Start here" lines
    /// (one covering the stack of three pull requests), one sentence on the long thread, five entries set aside.
    static var insights: AIInsights {
        AIInsights(
            startHere: [
                StartHereLine(text: "Re-review #1482. mkral addressed both of your points.", keys: ["acme/web#1482"]),
                StartHereLine(text: "Answer lhorak on #897. He wants the provider event id in the key.", keys: ["acme/api#897"]),
                StartHereLine(text: "Review mkral's checkout stack, bottom first. Three small steps, all green.",
                              keys: ["acme/web#1506", "acme/web#1507", "acme/web#1508"]),
            ],
            entrySummaries: [
                "acme/api#902": "Agreed on per-token limits with a default of 10 a minute. One question is waiting for you: should the TTL come from config?",
            ],
            setAside: [
                "acme/web#1444": "Bot rebased it, nothing asked of you",
                "acme/api#870": "CI passed again on a PR you approved",
                "acme/infra#298": "Bot comment on a thread you follow",
                "acme/web#1431": "A thank-you after your review",
                "acme/docs#205": "Typo fixes, you were only thanked",
            ],
            generatedAt: now)
    }

    /// A deploy bot's comment, as GitHub sends it: HTML comments, a table, an image, a <details> block.
    static let demoBotComment = """
        <!-- NETLIFY DEPLOY COMMENT GENERATED BY ACTIONS_NETLIFY - APP ID SHA256: 5a2b -->
        ### <span aria-hidden="true">✅</span> Deploy Preview for *acme-web* ready!

        |  Name | Link |
        |:-:|------------------------|
        |<span aria-hidden="true">🔨</span> Latest commit | 8f3c2e1 |
        |<span aria-hidden="true">🔍</span> Latest deploy log | https://app.netlify.com/sites/acme-web/deploys/6758 |
        |<span aria-hidden="true">😎</span> Deploy Preview | [https://deploy-preview-1482--acme-web.netlify.app](https://deploy-preview-1482--acme-web.netlify.app) |
        |<span aria-hidden="true">📱</span> Preview on mobile | <details><summary> Toggle QR Code... </summary><br /><br />![QR Code](https://app.netlify.com/qr-code/abc)<br /><br />_Use your smartphone camera to open QR code link._</details> |
        ---

        <details>
        <summary>Lighthouse scores</summary>

        | Category | Score |
        | --- | --- |
        | Performance | 91 |
        </details>

        **Bundle size** changed for 4 chunks:

        - `checkout.js`: 41.2 kB → 38.9 kB
        - `vendor.js`: 210.4 kB → 210.6 kB
        - `forms.js`: 12.0 kB → 12.8 kB
        - `retry.js`: new, 1.1 kB

        ![Bundle chart](https://example.com/chart.png)

        _To edit notification comments on pull requests, go to your [Netlify site configuration](https://app.netlify.com/sites/acme-web/configuration/notifications#deploy-notifications)._
        """
}
