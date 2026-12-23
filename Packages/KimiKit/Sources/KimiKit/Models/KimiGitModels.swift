import Foundation

public struct KimiGitStatus: Codable, Equatable, Sendable {
    public var branch: String
    public var ahead: Int
    public var behind: Int
    public var entries: [String: String]
    public var additions: Int
    public var deletions: Int
    public var pullRequest: KimiPullRequest?
    public var upstream: String?
    public var head: String?
    public var detached: Bool?
    public var pullRequestStatus: String?
    public var pullRequestError: String?

    public init(
        branch: String = "",
        ahead: Int = 0,
        behind: Int = 0,
        entries: [String: String] = [:],
        additions: Int = 0,
        deletions: Int = 0,
        pullRequest: KimiPullRequest? = nil,
        upstream: String? = nil,
        head: String? = nil,
        detached: Bool? = nil,
        pullRequestStatus: String? = nil,
        pullRequestError: String? = nil
    ) {
        self.branch = branch
        self.ahead = ahead
        self.behind = behind
        self.entries = entries
        self.additions = additions
        self.deletions = deletions
        self.pullRequest = pullRequest
        self.upstream = upstream
        self.head = head
        self.detached = detached
        self.pullRequestStatus = pullRequestStatus
        self.pullRequestError = pullRequestError
    }

    private enum CodingKeys: String, CodingKey {
        case branch, ahead, behind, entries, additions, deletions
        case pullRequest = "pullRequest"
        case upstream, head, detached
        case pullRequestStatus = "pull_request_status"
        case pullRequestError = "pull_request_error"
    }

    private enum ExtraKeys: String, CodingKey {
        case snakePullRequest = "pull_request"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let extra = try? decoder.container(keyedBy: ExtraKeys.self)
        self.init(
            branch: c.decodeStrictString(forKey: .branch) ?? "",
            ahead: c.decodeLenientInt(forKey: .ahead) ?? 0,
            behind: c.decodeLenientInt(forKey: .behind) ?? 0,
            entries: (try? c.decode([String: String].self, forKey: .entries)) ?? [:],
            additions: c.decodeLenientInt(forKey: .additions) ?? 0,
            deletions: c.decodeLenientInt(forKey: .deletions) ?? 0,
            pullRequest: (try? c.decode(KimiPullRequest.self, forKey: .pullRequest))
                ?? extra.flatMap { try? $0.decode(KimiPullRequest.self, forKey: .snakePullRequest) },
            upstream: c.decodeStrictString(forKey: .upstream),
            head: c.decodeStrictString(forKey: .head),
            detached: c.decodeLenientBool(forKey: .detached),
            pullRequestStatus: c.decodeStrictString(forKey: .pullRequestStatus),
            pullRequestError: c.decodeStrictString(forKey: .pullRequestError)
        )
    }
}

public struct KimiFileDiff: Codable, Equatable, Sendable {
    public var path: String
    public var diff: String
    public var truncated: Bool

    public init(path: String = "", diff: String = "", truncated: Bool = false) {
        self.path = path
        self.diff = diff
        self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            diff: c.decodeStrictString(forKey: .diff) ?? "",
            truncated: c.decodeLenientBool(forKey: .truncated) ?? false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, diff, truncated
    }
}
