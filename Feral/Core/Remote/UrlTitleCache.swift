import Foundation
import KimiKit

/// 链接标题卡解析结果（只承诺 title + siteName）。
nonisolated struct RemoteLinkMetadata: Equatable, Sendable {
    var title: String?
    var siteName: String?

    var hasTitle: Bool {
        guard let title else { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// `urlMetadata` 链接标题缓存：
/// - 200 条 FIFO 内存缓存（只缓存非空 title），10 分钟 TTL；
/// - 同 server + URL 的 in-flight 请求去重，并发上限 2；
/// - 按 serverID 记录 `endpointUnavailable` / 版本门负缓存，不再重复请求。
actor UrlTitleCache {
    static let shared = UrlTitleCache()

    typealias Fetch = @Sendable (String) async throws -> (title: String?, siteName: String?)

    private struct Entry: Sendable {
        let title: String
        let siteName: String?
        let fetchedAt: Date
    }

    private struct InFlight {
        let token: UUID
        let task: Task<RemoteLinkMetadata?, Never>
    }

    private let maxEntries: Int
    private let ttl: TimeInterval
    private let maxConcurrent: Int
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var fifoOrder: [String] = []
    private var unsupportedServers: Set<String> = []
    private var inFlight: [String: InFlight] = [:]
    private var activeFetches = 0
    private var permitWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        maxEntries: Int = 200,
        ttl: TimeInterval = 600,
        maxConcurrent: Int = 2,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.maxEntries = max(1, maxEntries)
        self.ttl = ttl
        self.maxConcurrent = max(1, maxConcurrent)
        self.now = now
    }

    var count: Int { entries.count }

    func isUnsupported(serverID: String) -> Bool {
        unsupportedServers.contains(serverID)
    }

    func markUnsupported(serverID: String) {
        unsupportedServers.insert(serverID)
    }

    func clear() {
        entries.removeAll()
        fifoOrder.removeAll()
        unsupportedServers.removeAll()
    }

    func cachedTitle(for url: String, serverID: String) -> RemoteLinkMetadata? {
        let key = Self.key(serverID: serverID, url: url)
        guard let entry = entries[key] else { return nil }
        guard now().timeIntervalSince(entry.fetchedAt) < ttl else {
            entries[key] = nil
            fifoOrder.removeAll { $0 == key }
            return nil
        }
        return RemoteLinkMetadata(title: entry.title, siteName: entry.siteName)
    }

    func resolve(
        serverID: String,
        url: String,
        canUseMetadata: Bool = true,
        fetch: @escaping Fetch
    ) async -> RemoteLinkMetadata? {
        guard canUseMetadata else {
            unsupportedServers.insert(serverID)
            return nil
        }
        guard !unsupportedServers.contains(serverID) else { return nil }
        if let cached = cachedTitle(for: url, serverID: serverID) { return cached }
        let key = Self.key(serverID: serverID, url: url)
        if let existing = inFlight[key] {
            return await existing.task.value
        }
        let token = UUID()
        let task = Task<RemoteLinkMetadata?, Never> { [weak self] in
            guard let self else { return nil }
            await self.acquirePermit()
            let metadata: RemoteLinkMetadata?
            do {
                let result = try await fetch(url)
                let title = result.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let site = result.siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanSite = (site?.isEmpty ?? true) ? nil : site
                let cleanTitle = title.isEmpty ? nil : title
                metadata = RemoteLinkMetadata(title: cleanTitle, siteName: cleanSite)
                if cleanTitle != nil, let metadata {
                    await self.store(metadata, key: key)
                }
            } catch {
                if Self.isUnsupported(error) {
                    await self.markUnsupported(serverID: serverID)
                }
                metadata = nil
            }
            await self.releasePermit()
            await self.finishFlight(key: key, token: token)
            return metadata
        }
        inFlight[key] = InFlight(token: token, task: task)
        return await task.value
    }

    private func store(_ metadata: RemoteLinkMetadata, key: String) async {
        guard let title = metadata.title, !title.isEmpty else { return }
        if entries[key] == nil {
            fifoOrder.append(key)
        }
        entries[key] = Entry(title: title, siteName: metadata.siteName, fetchedAt: now())
        while fifoOrder.count > maxEntries {
            let oldest = fifoOrder.removeFirst()
            entries[oldest] = nil
        }
    }

    private func finishFlight(key: String, token: UUID) async {
        if inFlight[key]?.token == token {
            inFlight[key] = nil
        }
    }

    private func acquirePermit() async {
        if activeFetches < maxConcurrent {
            activeFetches += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            permitWaiters.append(continuation)
        }
    }

    private func releasePermit() {
        if permitWaiters.isEmpty {
            activeFetches = max(0, activeFetches - 1)
        } else {
            let next = permitWaiters.removeFirst()
            next.resume()
        }
    }

    private static func key(serverID: String, url: String) -> String {
        "\(serverID)|\(url)"
    }

    private static func isUnsupported(_ error: any Error) -> Bool {
        if error is KimiMetaGateError { return true }
        if let kimi = error as? KimiError {
            return kimi.kind == .endpointUnavailable || kimi.kind == .unsupportedCapability
        }
        if let remote = error as? RemoteError {
            return remote.endpointUnavailable
        }
        return false
    }
}
