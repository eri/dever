import Foundation

/// What the Releases screen reads from GitHub (`ReleaseStore.refreshFeed`): the heads (under two
/// kilobytes, every poll), then, only when one of them moved, the pull requests merged into
/// staging and production and the published versions.
extension GitHubClient {
    private struct ReleasePullNode: Decodable {
        struct Author: Decodable { var login: String }
        struct Commit: Decodable { var oid: String }
        struct Labels: Decodable { struct Node: Decodable { var name: String }; var nodes: [Node] }
        var number: Int
        var title: String
        var url: String
        var mergedAt: String?
        var headRefName: String?
        var author: Author?
        var mergeCommit: Commit?
        var labels: Labels?

        var pull: ReleaseBoard.Pull? {
            guard let url = URL(string: url), let mergedAt = mergedAt.flatMap(GitHubClient.isoDate) else { return nil }
            return .init(number: number, title: title, url: url, branch: headRefName ?? "", author: author?.login ?? "ghost",
                         mergedAt: mergedAt, mergeCommit: mergeCommit?.oid, labels: labels?.nodes.map(\.name) ?? [])
        }
    }

    private struct ReleasePullPage: Decodable {
        struct Info: Decodable { var hasNextPage: Bool; var endCursor: String? }
        var pageInfo: Info?
        var nodes: [ReleasePullNode]
    }

    private static let pullFields = "number title url mergedAt headRefName author { login } mergeCommit { oid } labels(first: 20) { nodes { name } }"

    static func isoDate(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s) }

    private static func owner(_ repo: String) -> [String: Any] {
        let parts = repo.split(separator: "/", maxSplits: 1).map(String.init)
        return ["owner": parts.first ?? "", "name": parts.count > 1 ? parts[1] : ""]
    }

    /// The two branches' heads, the commits only production has, the last staging build, the latest QA tags and
    /// the open release pull request: what tells whether anything moved.
    func releaseHeads(_ repo: String, staging: String, production: String, tagPrefix: String) async throws -> ReleaseBoard.Heads {
        struct Answer: Decodable {
            struct Repo: Decodable {
                struct Target: Decodable {
                    struct Inner: Decodable { var oid: String?; var committedDate: String? }
                    var oid: String?
                    var committedDate: String?
                    /// An annotated tag points at a tag object, which points at the commit.
                    var target: Inner?
                }
                struct Comparison: Decodable { struct Commits: Decodable { struct Node: Decodable { var oid: String }; var nodes: [Node] }; var commits: Commits? }
                struct Branch: Decodable { var target: Target?; var compare: Comparison? }
                struct Tags: Decodable { struct Node: Decodable { var name: String; var target: Target? }; var nodes: [Node] }
                struct Open: Decodable { struct Node: Decodable { var number: Int; var url: String }; var nodes: [Node] }
                struct Builds: Decodable {
                    struct Node: Decodable { var tagName: String; var isPrerelease: Bool; var isDraft: Bool; var tagCommit: Target? }
                    var nodes: [Node]
                }
                var builds: Builds?
                var staging: Branch?
                var production: Branch?
                var tags: Tags?
                var open: Open?
            }
            var repository: Repo?
        }
        var variables = Self.owner(repo)
        variables["staging"] = "refs/heads/\(staging)"
        variables["production"] = "refs/heads/\(production)"
        variables["productionName"] = production
        variables["stagingName"] = staging
        variables["prefix"] = tagPrefix
        let answer = try await graphql("""
        query($owner: String!, $name: String!, $staging: String!, $production: String!, $productionName: String!, $stagingName: String!, $prefix: String!) {
          repository(owner: $owner, name: $name) {
            staging: ref(qualifiedName: $staging) { target { oid } compare(headRef: $productionName) { commits(last: 20) { nodes { oid } } } }
            production: ref(qualifiedName: $production) { target { oid } }
            tags: refs(refPrefix: "refs/tags/", query: $prefix, first: 5, orderBy: { field: TAG_COMMIT_DATE, direction: DESC }) {
              nodes { name target { oid ... on Commit { committedDate } ... on Tag { target { oid ... on Commit { committedDate } } } } } }
            open: pullRequests(baseRefName: $productionName, headRefName: $stagingName, states: OPEN, first: 1) { nodes { number url } }
            builds: releases(first: 3, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { tagName isPrerelease isDraft tagCommit { oid committedDate } } }
          } }
        """, variables: variables, as: Answer.self)
        guard let r = answer.repository else { throw AppError.message("GitHub: \(repo) not found, or this account cannot see it") }
        var heads = ReleaseBoard.Heads(staging: r.staging?.target?.oid, production: r.production?.target?.oid)
        heads.productionOnly = r.staging?.compare?.commits?.nodes.map(\.oid) ?? []
        heads.tags = (r.tags?.nodes ?? []).compactMap { node in
            // `query` matches anywhere in the name: only the tags that start with the prefix count.
            guard node.name.hasPrefix(tagPrefix), let target = node.target else { return nil }
            let sha = target.target?.oid ?? target.oid
            let date = (target.target?.committedDate ?? target.committedDate).flatMap(Self.isoDate)
            guard let sha, let date else { return nil }
            return ReleaseBoard.Tag(name: node.name, sha: sha, date: date)
        }
        // No tag from QA: the last staging build (a published prerelease) says how far staging was
        // deployed, the nearest thing to "tested up to" a repository without the tag can tell.
        if heads.tags.isEmpty, let build = r.builds?.nodes.first(where: { $0.isPrerelease && !$0.isDraft }),
           let sha = build.tagCommit?.oid, let date = build.tagCommit?.committedDate.flatMap(Self.isoDate) {
            heads.tags = [.init(name: build.tagName, sha: sha, date: date)]
        }
        if let open = r.open?.nodes.first, let url = URL(string: open.url) { heads.openRelease = .init(number: open.number, url: url) }
        return heads
    }

    struct ReleasePage {
        var staged: [ReleaseBoard.Pull]
        var shipped: [ReleaseBoard.Pull] = []
        var versions: [ReleaseBoard.Version] = []
        /// Where the next page of staging merges starts; nil at the end.
        var next: String?
    }

    /// The 100 pull requests merged into staging that changed last, the 30 merged into production
    /// and the 50 latest published versions: one request, about 50 kB.
    func releasePage(_ repo: String, staging: String, production: String) async throws -> ReleasePage {
        struct Answer: Decodable {
            struct Repo: Decodable {
                struct Releases: Decodable {
                    struct Node: Decodable { var tagName: String; var publishedAt: String?; var isPrerelease: Bool; var isDraft: Bool }
                    var nodes: [Node]
                }
                var staged: ReleasePullPage
                var shipped: ReleasePullPage
                var releases: Releases?
                var latestRelease: Releases.Node?
            }
            var repository: Repo?
        }
        var variables = Self.owner(repo)
        variables["staging"] = staging
        variables["production"] = production
        let answer = try await graphql("""
        query($owner: String!, $name: String!, $staging: String!, $production: String!) { repository(owner: $owner, name: $name) {
          staged: pullRequests(baseRefName: $staging, states: MERGED, first: 100, orderBy: { field: UPDATED_AT, direction: DESC }) {
            pageInfo { hasNextPage endCursor } nodes { \(Self.pullFields) } }
          shipped: pullRequests(baseRefName: $production, states: MERGED, first: 30, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes { \(Self.pullFields) } }
          releases(first: 50, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { tagName publishedAt isPrerelease isDraft } }
          latestRelease { tagName publishedAt isPrerelease isDraft }
        } }
        """, variables: variables, as: Answer.self)
        guard let r = answer.repository else { throw AppError.message("GitHub: \(repo) not found, or this account cannot see it") }
        // Where every staging build publishes a prerelease, the 50 latest hold no version at all:
        // `latestRelease` (never a prerelease) names at least the last one.
        var listed = r.releases?.nodes ?? []
        if let latest = r.latestRelease, !listed.contains(where: { $0.tagName == latest.tagName }) { listed.append(latest) }
        let versions = listed.compactMap { node -> ReleaseBoard.Version? in
            guard !node.isPrerelease, !node.isDraft, let date = node.publishedAt.flatMap(Self.isoDate) else { return nil }
            return .init(name: node.tagName, date: date)
        }
        return ReleasePage(staged: r.staged.nodes.compactMap(\.pull), shipped: r.shipped.nodes.compactMap(\.pull), versions: versions,
                           next: r.staged.pageInfo?.hasNextPage == true ? r.staged.pageInfo?.endCursor : nil)
    }

    /// One more page of staging merges, for the content of the releases already listed.
    func releaseHistory(_ repo: String, staging: String, after cursor: String) async throws -> ReleasePage {
        struct Answer: Decodable {
            struct Repo: Decodable { var staged: ReleasePullPage }
            var repository: Repo?
        }
        var variables = Self.owner(repo)
        variables["staging"] = staging
        variables["after"] = cursor
        let answer = try await graphql("""
        query($owner: String!, $name: String!, $staging: String!, $after: String) { repository(owner: $owner, name: $name) {
          staged: pullRequests(baseRefName: $staging, states: MERGED, first: 100, after: $after, orderBy: { field: UPDATED_AT, direction: DESC }) {
            pageInfo { hasNextPage endCursor } nodes { \(Self.pullFields) } }
        } }
        """, variables: variables, as: Answer.self)
        guard let page = answer.repository?.staged else { throw AppError.message("GitHub: \(repo) not found, or this account cannot see it") }
        return ReleasePage(staged: page.nodes.compactMap(\.pull), next: page.pageInfo?.hasNextPage == true ? page.pageInfo?.endCursor : nil)
    }

    /// Classifies a pull request merged after the QA tag: adds the kind's label (GitHub creates a
    /// label it does not know), then removes another kind's label if one was there. Answers the
    /// pull request's labels as GitHub now has them.
    func setReleaseKind(_ repo: String, number: Int, kind: ReleaseBoard.Kind) async throws -> [String] {
        struct Label: Decodable { var name: String }
        let path = "/repos/\(repo)/issues/\(number)/labels"
        var labels = try JSONDecoder().decode([Label].self, from: try await send("POST", path, json: ["labels": [kind.label]])).map(\.name)
        for other in ReleaseBoard.Kind.allCases where other != kind {
            guard let stale = labels.first(where: { $0.lowercased() == other.label }) else { continue }
            let name = stale.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? stale
            labels = try JSONDecoder().decode([Label].self, from: try await send("DELETE", "\(path)/\(name)")).map(\.name)
        }
        return labels
    }
}
