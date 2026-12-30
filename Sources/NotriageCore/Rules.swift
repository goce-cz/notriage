import Foundation

/// Turns a snapshot into the entries of each tab. Pure: no I/O, no clock, no globals.
/// Every Tab is present as a key; tabs with nothing in them map to an empty array.
/// `settings` defaults to the built-in behaviour. `timelines` (by item key) decide the Reviewed tab: a pull request
/// without one is not placed there.
public func triage(_ snapshot: Snapshot, settings: Settings.Rules = .init(), timelines: [String: [TimelineEvent]] = [:]) -> [Tab: [Entry]] {
    let v = snapshot.viewer.lowercased()
    var result: [Tab: [Entry]] = [:]
    for tab in Tab.allCases { result[tab] = [] }
    var shown = Set<String>()  // lowercased "repo#number" of items placed in tabs 1 to 5

    for item in snapshot.items {
        let isMine = same(item.author, v)
        // Rule 0: someone else's draft never appears in tabs 1 to 5.
        if item.isDraft && !isMine && settings.hideOthersDrafts { continue }
        guard let (tab, reason, tone, newsAt) = classify(item, viewer: v, teamMembers: snapshot.teamMembers, settings: settings,
                                                         timeline: timelines[item.key]) else { continue }
        result[tab, default: []].append(entry(tab, item, reason, tone, newsAt: newsAt))
        shown.insert(key(item.repo, item.number))
    }

    // Rule 6: mentions not already shown above. One entry per item; a direct mention wins over a team one.
    var mentionIndex: [String: Int] = [:]
    var mentions: [Entry] = []
    for m in snapshot.mentions {
        let k = key(m.repo, m.number)
        if shown.contains(k) { continue }
        if m.isDraft && !m.isDirect { continue }
        if m.isDraft && m.isDirect && !settings.showDirectMentionsInDrafts { continue }
        if !m.isDirect && !settings.showTeamMentions { continue }
        let e = Entry(tab: .mention, repo: m.repo, number: m.number, title: m.title, url: m.url,
                      reason: m.isDirect ? "You were mentioned" : "Your team was mentioned", tone: .neutral, updatedAt: m.updatedAt)
        if let i = mentionIndex[k] {
            if m.isDirect && mentions[i].reason != "You were mentioned" { mentions[i] = e }
        } else {
            mentionIndex[k] = mentions.count
            mentions.append(e)
        }
    }
    result[.mention] = mentions

    for tab in Tab.allCases { result[tab] = result[tab]!.sorted(by: newestFirst) }
    return result
}

// MARK: - Tabs 1 to 5, in precedence order

private func classify(_ item: Item, viewer v: String, teamMembers: [String: [String]], settings: Settings.Rules,
                      timeline: [TimelineEvent]?) -> (Tab, String, Tone, newsAt: Date?)? {
    let isMine = same(item.author, v)

    // Others' drafts only get here when hideOthersDrafts is off; then they are treated like any other PR.
    if item.isPullRequest && !isMine && (!item.isDraft || !settings.hideOthersDrafts) {
        // 1. direct
        if item.requestedUsers.contains(where: { same($0, v) }) {
            return (.direct, directReason(item, viewer: v), .review, nil)
        }
        // 2. team
        if let team = item.requestedTeams.first(where: { waitingTeam($0, item: item, viewer: v, teamMembers: teamMembers, settings: settings) }) {
            return (.team, "\(item.author) asked @\(team.key)", .review, nil)
        }
    }

    // 3. reviewed: the conversation went on since the viewer's last word
    if settings.showReviewed, let news = reviewedNews(item, timeline: timeline, viewer: v) {
        return (.reviewed, news.reason, .neutral, news.latest)
    }

    // 4. mine
    if item.isPullRequest && isMine && (!item.isDraft || settings.mineIncludeDrafts),
       let (reason, tone) = mineStatus(item, viewer: v, settings: settings) {
        return (.mine, reason, tone, nil)
    }

    // 5. assigned
    let assignedKindShown = item.isPullRequest ? settings.assignedIncludePullRequests : settings.assignedIncludeIssues
    if !isMine && assignedKindShown && item.assignees.contains(where: { same($0, v) }) {
        return (.assigned, item.isPullRequest ? "Assigned to you" : "Issue assigned to you", .neutral, nil)
    }
    return nil
}

private func directReason(_ item: Item, viewer v: String) -> String {
    let lastRequest = item.reviewRequests.filter { $0.user.map { same($0, v) } ?? false }.map(\.at).max()
    if let lastRequest, item.reviews.contains(where: { same($0.author, v) && $0.submittedAt < lastRequest }) {
        return "\(item.author) re-requested your review"
    }
    return "\(item.author) asked for your review"
}

/// True when `team` is the viewer's team and nobody on it has picked the review up yet.
private func waitingTeam(_ team: TeamRef, item: Item, viewer v: String, teamMembers: [String: [String]], settings: Settings.Rules) -> Bool {
    guard let members = lookup(team, in: teamMembers) else {
        return true  // membership unreadable: assume it is ours and still waiting
    }
    guard members.contains(where: { same($0, v) }) else { return false }
    if !settings.teamHideWhenPickedUp { return true }
    let others = Set(members.map { $0.lowercased() }).subtracting([v, item.author.lowercased()])
    let lastRequest = item.reviewRequests.filter { $0.team.map { same($0.key, team.key) } ?? false }.map(\.at).max()
    let pickedUp = item.reviews.contains { r in
        others.contains(r.author.lowercased()) && (lastRequest.map { r.submittedAt > $0 } ?? true)
            && (settings.teamCommentCountsAsPickedUp || r.state == .approved || r.state == .changesRequested)
    }
    return !pickedUp
}

private func lookup(_ team: TeamRef, in teamMembers: [String: [String]]) -> [String]? {
    if let exact = teamMembers[team.key] { return exact }
    return teamMembers.first(where: { same($0.key, team.key) })?.value
}

private func mineStatus(_ item: Item, viewer v: String, settings: Settings.Rules) -> (String, Tone)? {
    let open = item.threads.filter { !$0.isResolved && !($0.lastCommentAuthor.map { same($0, v) } ?? false) }.count
    let threadText = open == 1 ? "1 open thread" : "\(open) open threads"

    if settings.mineShowChangesRequested && item.reviewDecision == .changesRequested {
        let reviewer = item.reviews.enumerated()
            .filter { $0.element.state == .changesRequested }
            .max { ($0.element.submittedAt, $0.offset) < ($1.element.submittedAt, $1.offset) }?.element.author
        let head = reviewer.map { "\($0) requested changes" } ?? "Changes requested"
        return (open > 0 ? "\(head), \(threadText)" : head, .blocked)
    }
    if settings.mineShowFailingCI && item.checks == .failure { return ("CI is failing", .blocked) }
    if settings.mineShowOpenThreads && open > 0 { return (threadText, .blocked) }
    if settings.mineShowReadyToMerge, item.reviewDecision == .approved, item.mergeable == true, item.checks != .failure, item.checks != .pending,
       !(item.autoMergeEnabled && settings.mineReadyOnlyWithoutAutoMerge), !item.isDraft {
        // Latest review per author (reviews are oldest first; later entries win, ties keep list order).
        var latest: [String: (Int, Review)] = [:]
        for (i, r) in item.reviews.enumerated() {
            let a = r.author.lowercased()
            if let cur = latest[a], (cur.1.submittedAt, cur.0) > (r.submittedAt, i) { continue }
            latest[a] = (i, r)
        }
        let n = latest.values.filter { $0.1.state == .approved }.count
        return (n > 0 ? "Approved by \(n), ready to merge" : "Approved, ready to merge", .ready)
    }
    return nil  // waiting on others
}

// MARK: - Helpers

private func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
private func key(_ repo: String, _ number: Int) -> String { "\(repo.lowercased())#\(number)" }

private func entry(_ tab: Tab, _ item: Item, _ reason: String, _ tone: Tone, newsAt: Date?) -> Entry {
    Entry(tab: tab, repo: item.repo, number: item.number, title: item.title, url: item.url, reason: reason, tone: tone, updatedAt: item.updatedAt,
          newsAt: newsAt)
}

private func newestFirst(_ a: Entry, _ b: Entry) -> Bool {
    if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
    if a.repo != b.repo { return a.repo < b.repo }
    return a.number < b.number
}
