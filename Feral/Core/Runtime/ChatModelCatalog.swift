import Foundation
import Observation

/// 给同步读取方（`ChatProvider.models` / `ChatLlmConfig`）用的线程安全目录快照。
final class ChatModelSnapshot: @unchecked Sendable {
    static let shared = ChatModelSnapshot(
        initial: ChatModelCache().load()?.models ?? ChatProviderProfile.openCodeGo.models
    )

    private let lock = NSLock()
    private var storage: [ChatModel]

    init(initial: [ChatModel] = []) {
        storage = initial
    }

    var models: [ChatModel] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func replace(_ models: [ChatModel]) {
        lock.lock()
        defer { lock.unlock() }
        storage = models
    }
}

/// models.dev 模型目录：启动先用缓存，过期后台刷新；失败保留旧清单。
@MainActor
@Observable
final class ChatModelCatalog {
    static let shared = ChatModelCatalog()
    static let cacheTTL: TimeInterval = 24 * 60 * 60

    private(set) var models: [ChatModel]
    private(set) var fetchedAt: Date?
    private(set) var isRefreshing = false

    private let cache: ChatModelCache
    private let client: ChatModelCatalogClient
    private let snapshot: ChatModelSnapshot
    private let now: () -> Date
    private var etag: String?
    private var refreshTask: Task<Void, Never>?

    init(
        cache: ChatModelCache = ChatModelCache(),
        client: ChatModelCatalogClient = ChatModelCatalogClient(),
        snapshot: ChatModelSnapshot = .shared,
        now: @escaping () -> Date = Date.init,
        fallback: [ChatModel] = ChatProviderProfile.openCodeGo.models
    ) {
        self.cache = cache
        self.client = client
        self.snapshot = snapshot
        self.now = now
        let stored = cache.load()
        let initial = stored?.models ?? fallback
        let backfilled = ContextBudget.backfillingContextLimits(in: initial)
        self.models = backfilled
        self.fetchedAt = stored?.fetchedAt
        self.etag = stored?.etag
        snapshot.replace(backfilled)
        if let stored, backfilled != stored.models {
            // 老缓存缺 contextLimit：回填后顺手写回磁盘缓存，不依赖重新下载 models.dev。
            cache.save(.init(models: backfilled, fetchedAt: stored.fetchedAt, etag: stored.etag))
        }
    }

    func refreshIfNeeded() async {
        if let fetchedAt, now().timeIntervalSince(fetchedAt) < Self.cacheTTL {
            return
        }
        await refresh()
    }

    func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        isRefreshing = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefresh()
        }
        refreshTask = task
        await task.value
        refreshTask = nil
        isRefreshing = false
    }

    private func performRefresh() async {
        do {
            switch try await client.fetch(etag: etag) {
            case .updated(let models, let newEtag):
                let stamp = now()
                let merged = ContextBudget.backfillingContextLimits(in: models)
                self.models = merged
                fetchedAt = stamp
                etag = newEtag
                snapshot.replace(merged)
                cache.save(.init(models: merged, fetchedAt: stamp, etag: newEtag))
            case .notModified:
                let stamp = now()
                let merged = ContextBudget.backfillingContextLimits(in: models)
                self.models = merged
                fetchedAt = stamp
                snapshot.replace(merged)
                cache.save(.init(models: merged, fetchedAt: stamp, etag: etag))
            }
        } catch {
            // 刷新失败保留旧目录。
        }
    }
}
