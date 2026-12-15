import Foundation
import Testing
@testable import NotriageCore

func spr(_ number: Int, head: String?, base: String?, repo: String = "acme/app", headRepo: String? = nil, isPR: Bool = true) -> Item {
    Item(repo: repo, number: number, title: "PR \(number)", url: "https://github.com/\(repo)/pull/\(number)", author: "jirist",
         isPullRequest: isPR, updatedAt: t(Double(number)), headRefName: head, baseRefName: base, headRepo: headRepo)
}

private func numbers(_ s: [[Item]]) -> [[Int]] { s.map { $0.map(\.number) } }

@Suite struct StacksTests {
    @Test func linearChainBottomFirstWhateverTheInputOrder() {
        let items = [spr(3, head: "c", base: "b"), spr(1, head: "a", base: "main"), spr(2, head: "b", base: "a")]
        #expect(numbers(stacks(in: items)) == [[1, 2, 3]])
    }

    @Test func singlePRIsNotAStack() {
        #expect(stacks(in: [spr(1, head: "a", base: "main")]).isEmpty)
        #expect(stacks(in: [spr(1, head: "a", base: "main"), spr(2, head: "b", base: "main")]).isEmpty)
    }

    @Test func stackWhoseBottomIsNotFetchedStillLinksTheRest() {
        // #2 sits on a branch nobody in the snapshot owns; #3 sits on #2.
        #expect(numbers(stacks(in: [spr(2, head: "b", base: "a"), spr(3, head: "c", base: "b")])) == [[2, 3]])
    }

    @Test func branchingIsFlattenedParentFirst() {
        let items = [spr(1, head: "a", base: "main"), spr(4, head: "d", base: "b"), spr(2, head: "b", base: "a"),
                     spr(3, head: "c", base: "a"), spr(5, head: "e", base: "c")]
        // 1 -> {2 -> 4, 3 -> 5}; depth first, children by number.
        #expect(numbers(stacks(in: items)) == [[1, 2, 4, 3, 5]])
    }

    @Test func differentRepositoriesNeverLink() {
        let items = [spr(1, head: "a", base: "main", repo: "acme/app"), spr(2, head: "b", base: "a", repo: "acme/other")]
        #expect(stacks(in: items).isEmpty)
    }

    @Test func repoComparisonIsCaseInsensitive() {
        let items = [spr(1, head: "a", base: "main", repo: "Acme/App"), spr(2, head: "b", base: "a", repo: "acme/app", headRepo: "ACME/app")]
        #expect(numbers(stacks(in: items)) == [[1, 2]])
    }

    @Test func crossRepositoryHeadsAreIgnored() {
        // A fork's branch called "a" is not the same-repo branch "a".
        let items = [spr(1, head: "a", base: "main", headRepo: "someone/app"), spr(2, head: "b", base: "a")]
        #expect(stacks(in: items).isEmpty)
        let items2 = [spr(1, head: "a", base: "main"), spr(2, head: "b", base: "a", headRepo: "someone/app")]
        #expect(stacks(in: items2).isEmpty)
    }

    @Test func trunkHeadsDoNotStartAStack() {
        // A release PR develop -> main and a feature PR into develop are not a stack.
        let items = [spr(1, head: "develop", base: "main"), spr(2, head: "feat", base: "develop")]
        #expect(stacks(in: items).isEmpty)
        let items2 = [spr(1, head: "master", base: "release"), spr(2, head: "x", base: "master")]
        #expect(stacks(in: items2).isEmpty)
    }

    @Test func issuesAndMissingBranchesAreIgnored() {
        let items = [spr(1, head: "a", base: "main"), spr(2, head: "b", base: "a", isPR: false), spr(3, head: nil, base: "a"), spr(4, head: "d", base: nil)]
        #expect(stacks(in: items).isEmpty)
    }

    @Test func cyclesTerminateAndStartAtTheLowestNumber() {
        let two = [spr(7, head: "x", base: "y"), spr(5, head: "y", base: "x")]
        #expect(numbers(stacks(in: two)) == [[5, 7]])
        let three = [spr(3, head: "c", base: "b"), spr(1, head: "a", base: "c"), spr(2, head: "b", base: "a"), spr(9, head: "z", base: "b")]
        let s = stacks(in: three)
        #expect(s.count == 1)
        #expect(Set(s[0].map(\.number)) == [1, 2, 3, 9])
        #expect(s[0].first?.number == 1)
    }

    @Test func selfReferenceIsNotAStack() {
        #expect(stacks(in: [spr(1, head: "a", base: "a")]).isEmpty)
    }

    @Test func duplicateHeadBranchLowestNumberIsTheParent() {
        let items = [spr(4, head: "a", base: "main"), spr(2, head: "a", base: "main"), spr(6, head: "b", base: "a")]
        #expect(numbers(stacks(in: items)) == [[2, 6]])
    }

    @Test func duplicateItemsAreCountedOnce() {
        let a = spr(1, head: "a", base: "main"), b = spr(2, head: "b", base: "a")
        #expect(numbers(stacks(in: [a, b, a, b])) == [[1, 2]])
    }

    @Test func severalStacksAreOrderedByRepoThenBottomNumber() {
        let items = [spr(20, head: "q", base: "main"), spr(21, head: "r", base: "q"),
                     spr(10, head: "a", base: "main"), spr(11, head: "b", base: "a"),
                     spr(1, head: "a", base: "main", repo: "zed/z"), spr(2, head: "b", base: "a", repo: "zed/z"),
                     spr(1, head: "a", base: "main", repo: "abc/a"), spr(2, head: "b", base: "a", repo: "abc/a")]
        let s = stacks(in: items)
        #expect(s.map { $0[0].repo } == ["abc/a", "acme/app", "acme/app", "zed/z"])
        #expect(numbers(s) == [[1, 2], [10, 11], [20, 21], [1, 2]])
    }

    @Test func itemDecodesWithoutBranchFields() throws {
        let old = #"{"repo":"a/b","number":1,"title":"t","url":"u","author":"x","isPullRequest":true,"isDraft":false,"updatedAt":"2026-01-01T00:00:00Z","assignees":[],"autoMergeEnabled":false,"requestedUsers":[],"requestedTeams":[],"reviewRequests":[],"reviews":[],"threads":[]}"#
        let item = try JSONDecoder.triage.decode(Item.self, from: Data(old.utf8))
        #expect(item.headRefName == nil && item.baseRefName == nil && item.headRepo == nil)
    }
}
