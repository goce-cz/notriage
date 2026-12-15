import Foundation

// Stacked pull requests: PR B is stacked on PR A when B merges into A's branch.
// Deterministic, no AI. Used by the AI prompt so "Start here" treats a stack as one unit.

/// Branch names that start a stack rather than continue one: a PR whose head is one of these
/// (a release PR from develop into main, say) is never the parent of another PR.
let trunkBranchNames: Set<String> = ["main", "master", "trunk", "develop", "development", "dev"]

/// Stacks of open pull requests among `items`, each bottom first, only stacks of two or more.
///
/// Within one repository, PR B sits on PR A when `B.baseRefName == A.headRefName`, both are open pull
/// requests with known branches, neither comes from a fork (`headRepo` nil or equal to `repo`) and A's
/// head is not a trunk-like branch (main, master, ...). When several PRs sit on the same parent the
/// tree is returned flattened parent first (depth first, children by number). When two PRs share a head
/// branch the lower number is the parent. Cycles are broken at their lowest-numbered PR.
/// Stacks are ordered by repository, then by the number of their bottom PR.
public func stacks(in items: [Item]) -> [[Item]] {
    func eligible(_ i: Item) -> Bool {
        guard i.isPullRequest, let head = i.headRefName, let base = i.baseRefName, !head.isEmpty, !base.isEmpty else { return false }
        if let headRepo = i.headRepo, headRepo.lowercased() != i.repo.lowercased() { return false }
        return true
    }
    var byRepo: [String: [Item]] = [:]
    var seenKeys = Set<String>()
    for item in items where eligible(item) && seenKeys.insert(item.key).inserted {
        byRepo[item.repo.lowercased(), default: []].append(item)
    }

    var result: [[Item]] = []
    for repo in byRepo.keys.sorted() {
        let prs = byRepo[repo]!.sorted { $0.number < $1.number }
        // Head branch -> the PR that owns it (lowest number wins).
        var owner: [String: Int] = [:]
        for (i, pr) in prs.enumerated() where owner[pr.headRefName!] == nil { owner[pr.headRefName!] = i }

        var parent = [Int?](repeating: nil, count: prs.count)
        for (i, pr) in prs.enumerated() {
            let base = pr.baseRefName!
            guard !trunkBranchNames.contains(base.lowercased()), let p = owner[base], p != i else { continue }
            parent[i] = p
        }
        var children = [[Int]](repeating: [], count: prs.count)
        for (i, p) in parent.enumerated() { if let p { children[p].append(i) } }  // ascending by number already

        var visited = [Bool](repeating: false, count: prs.count)
        func flatten(_ root: Int) -> [Int] {
            var out: [Int] = []
            var stack = [root]
            while let n = stack.popLast() {
                if visited[n] { continue }
                visited[n] = true
                out.append(n)
                stack.append(contentsOf: children[n].reversed())  // lowest number first
            }
            return out
        }
        var repoStacks: [[Int]] = []
        // Proper roots first: PRs with no parent.
        for i in prs.indices where parent[i] == nil && !children[i].isEmpty {
            repoStacks.append(flatten(i))
        }
        // Whatever is left is in a cycle (or hangs off one): start at the lowest number.
        for i in prs.indices where !visited[i] && (parent[i] != nil || !children[i].isEmpty) {
            var root = i
            var seen = Set<Int>()
            while let p = parent[root], seen.insert(root).inserted { root = p }
            // `root` is now on the cycle; pick the cycle's lowest index as the bottom.
            var cycle = [root]
            var n = parent[root]
            while let x = n, x != root, !cycle.contains(x) { cycle.append(x); n = parent[x] }
            repoStacks.append(flatten(cycle.min()!))
        }
        for s in repoStacks.sorted(by: { prs[$0[0]].number < prs[$1[0]].number }) where s.count >= 2 {
            result.append(s.map { prs[$0] })
        }
    }
    return result
}
