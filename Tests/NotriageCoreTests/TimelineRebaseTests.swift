import Foundation
import Testing
@testable import NotriageCore

@Suite struct TimelineRebaseTests {
    /// A rebased long branch: commits come in their own connection and all carry the rebase date. They neither
    /// crowd the events out nor cut off the reviews made before the rebase.
    @Test func reviewsBeforeARebaseStay() throws {
        let json = """
        {"id":"PR_1","url":"https://example.test/pr/1",
         "timelineItems":{"pageInfo":{"hasPreviousPage":false},"nodes":[
           {"__typename":"HeadRefForcePushedEvent","id":"F1","createdAt":"2026-12-16T13:35:31Z","actor":{"login":"me"}}]},
         "pushes":{"nodes":[
           {"__typename":"PullRequestCommit","id":"C1","commit":{"oid":"a","committedDate":"2026-12-16T13:33:53Z","author":{"name":"Me","user":{"login":"me"}}}},
           {"__typename":"PullRequestCommit","id":"C2","commit":{"oid":"b","committedDate":"2026-12-16T13:35:19Z","author":{"name":"Me","user":{"login":"me"}}}}]},
         "reviews":{"pageInfo":{"hasPreviousPage":false},"nodes":[
           {"id":"R1","state":"COMMENTED","body":"","submittedAt":"2026-12-10T09:35:52Z","createdAt":"2026-12-10T08:44:51Z","author":{"login":"jan"},
            "comments":{"totalCount":1,"nodes":[{"id":"RC1","body":"Why this default?","createdAt":"2026-12-10T08:44:51Z","author":{"login":"jan"}}]}}]}}
        """
        let item = try JSONDecoder.triage.decode(TLItem.self, from: Data(json.utf8))
        let events = timelineEvents(item, ref: TimelineRef(repo: "o/r", number: 1, isPullRequest: true), viewer: "me")
        #expect(events.contains { $0.actor == "jan" && $0.kind == .comment })
        #expect(events.contains { $0.kind == .pushed && $0.detail == "2 commits" })
        #expect(events.last?.id == "F1")
    }
}
