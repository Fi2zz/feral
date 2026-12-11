import Foundation
import Observation

/// 一台已配对电脑的远程界面状态。所有远程数据只在内存里，server 是唯一真相。
@MainActor
@Observable
final class RemoteMonitorStore {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        case disconnected(String)
        case unauthorized
    }

    private(set) var phase: Phase = .idle
    private(set) var server: RemoteServer
    private(set) var serverInfo: RemoteServerInfo?
    let capabilities: RemoteCapabilities
    private(set) var sessions: [RemoteSession] = []
    private(set) var archivedSessions: [RemoteSession] = []
    private(set) var projects: [RemoteProject] = []
    private(set) var showsArchived = false
    private(set) var sessionActionError: String?
    private(set) var commands: [RemoteCommand] = []
    private(set) var models: [RemoteModelInfo] = []
    private(set) var agents: [RemoteAgentInfo] = []
    private(set) var mcpServers: [RemoteMCPServer] = []
    private(set) var controlError: String?
    private(set) var mentionFiles: [RemoteFileEntry] = []
    private(set) var shells: [RemoteShell] = []
    private(set) var jobs: [RemoteJob] = []
    private(set) var shellOutputs: [String: String] = [:]
    private(set) var outbox: [RemoteOutboxItem] = []
    private(set) var isShowingCached = false
    private(set) var pinnedSessionIDs: Set<String> = []
    private(set) var pinnedProjectIDs: Set<String> = []
    private(set) var mutedSessionIDs: Set<String> = []
    private(set) var activeSessionIDs: Set<String> = []
    private(set) var messages: [RemoteMessage] = []
    private(set) var earlierMessagesCursor: String?
    private(set) var isLoadingEarlier = false
    private(set) var contextUsage: RemoteContextUsage?
    private(set) var selectedSessionID: String?
    private(set) var inbox: [RemoteInboxItem] = []
    private(set) var pendingPermissions: [RemotePermissionRequest] = []
    private(set) var pendingForms: [RemoteFormRequest] = []
    private(set) var pendingError: String?
    private(set) var attentionSessionIDs: Set<String> = []
    private(set) var sendError: String?
    private(set) var isDetailVisible = false

    private let api: any RemoteAPI
    private let cache: RemoteCache
    private let defaults: UserDefaults
    private let persistServer: @Sendable (RemoteServer) -> Void
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var eventTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var generation = 0
    private var retryAttempt = 0
    private var isVisible = true
    private var parentIDs: [String: String?] = [:]
    private var imageCache: [String: Data] = [:]
    private var imageCacheOrder: [String] = []
    private var loadingImageKeys: Set<String> = []
    private let imageCacheLimit = 32 * 1024 * 1024

    init(
        server: RemoteServer,
        api: (any RemoteAPI)? = nil,
        cache: RemoteCache? = nil,
        defaults: UserDefaults = .standard,
        persistServer: @escaping @Sendable (RemoteServer) -> Void = { server in
            try? RemoteServerStore().upsert(server)
        },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.server = server
        self.capabilities = .forProvider(server.provider)
        self.api = api ?? RemoteAPIFactory.make(for: server)
        self.cache = cache ?? RemoteCache(serverID: server.id)
        self.defaults = defaults
        self.persistServer = persistServer
        self.sleep = sleep
        self.models = self.cache.loadModels() ?? []
        self.outbox = self.cache.loadOutbox()
        self.pinnedSessionIDs = Set(defaults.stringArray(forKey: "feral.remote.pins.\(server.id)") ?? [])
        self.pinnedProjectIDs = Set(defaults.stringArray(forKey: "feral.remote.projectPins.\(server.id)") ?? [])
        self.mutedSessionIDs = Set(defaults.stringArray(forKey: "feral.remote.muted.\(server.id)") ?? [])
    }

    var catchUpSessions: [RemoteSession] {
        sessions.filter { $0.isUnread || attentionSessionIDs.contains($0.id) }
    }

    func isPinned(_ id: String) -> Bool { pinnedSessionIDs.contains(id) }
    func isProjectPinned(_ id: String) -> Bool { pinnedProjectIDs.contains(id) }
    func isMuted(_ id: String) -> Bool { mutedSessionIDs.contains(id) }

    func togglePin(_ id: String) {
        if pinnedSessionIDs.contains(id) { pinnedSessionIDs.remove(id) }
        else { pinnedSessionIDs.insert(id) }
        defaults.set(Array(pinnedSessionIDs), forKey: "feral.remote.pins.\(server.id)")
        sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
    }

    func toggleProjectPin(_ id: String) {
        if pinnedProjectIDs.contains(id) { pinnedProjectIDs.remove(id) }
        else { pinnedProjectIDs.insert(id) }
        defaults.set(Array(pinnedProjectIDs), forKey: "feral.remote.projectPins.\(server.id)")
    }

    func toggleMute(_ id: String) {
        if mutedSessionIDs.contains(id) { mutedSessionIDs.remove(id) }
        else { mutedSessionIDs.insert(id) }
        defaults.set(Array(mutedSessionIDs), forKey: "feral.remote.muted.\(server.id)")
    }

    func searchSessions(_ query: String) async -> [RemoteSession] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, phase == .connected else { return sessions }
        return (try? await api.searchSessions(server: server, query: trimmed)) ?? []
    }


    var selectedSession: RemoteSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    /// 当前上下文用量的模型上限；模型目录还没加载到时为 nil。
    var contextLimit: Int? {
        guard let usage = contextUsage else { return nil }
        let matches: (RemoteModelInfo) -> Bool = {
            $0.modelID == usage.modelID || $0.catalogID == usage.modelID
        }
        // 消息里的 model ref 可能用目录键；先按 provider 找，再退回全局。
        return (models.first { $0.providerID == usage.modelProviderID && matches($0) }
            ?? models.first(where: matches))?.contextLimit
    }

    var isSelectedSessionWorking: Bool {
        guard let selectedSessionID else { return false }
        return activeSessionIDs.contains(selectedSessionID)
    }

    // MARK: - Lifecycle

    func connect() async {
        generation += 1
        let current = generation
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        phase = .connecting
        sendError = nil
        if let cached = cache.loadSessions(), sessions.isEmpty {
            applySessions(cached)
            isShowingCached = true
        }

        do {
            let (address, info) = try await chooseAddress()
            guard current == generation else { return }
            server = server.choosing(address)
            serverInfo = info
            persistServer(server)

            async let sessionsTask = api.sessions(server: server)
            async let activeTask = api.activeSessionIDs(server: server)
            // 模型目录在连接时就拉好，会话页进来能直接显示模型名而不是原始 ref。
            async let modelsTask = api.models(
                server: server, directory: selectedSession?.directory
            )
            let (loaded, active) = try await (sessionsTask, activeTask)
            let loadedModels = try? await modelsTask
            guard current == generation else { return }

            applySessions(loaded)
            activeSessionIDs = active
            if let loadedModels, !loadedModels.isEmpty {
                models = loadedModels
                cache.saveModels(loadedModels)
            }
            phase = .connected
            retryAttempt = 0
            isShowingCached = false
            cache.saveSessions(sessions)
            if let selectedSessionID {
                await loadDetail(selectedSessionID, generation: current)
            }
            startEvents(generation: current)
            await flushOutbox()
        } catch {
            guard current == generation else { return }
            let remote = (error as? RemoteError) ?? RemoteError(error.localizedDescription)
            if remote.statusCode == 401 {
                phase = .unauthorized
            } else {
                phase = .disconnected(remote.message)
                scheduleReconnect()
            }
        }
    }

    func retry() async {
        isVisible = true
        retryAttempt = 0
        await connect()
    }

    func disconnect() {
        isVisible = false
        suspend()
        messages = []
        inbox = []
        pendingPermissions = []
        pendingForms = []
        selectedSessionID = nil
        earlierMessagesCursor = nil
        isLoadingEarlier = false
        contextUsage = nil
        sendError = nil
    }

    func setVisible(_ visible: Bool) async {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            await connect()
        } else {
            suspend()
        }
    }

    /// 进后台只断开连接，保留选中会话和最后的消息；回前台再重连。
    private func suspend() {
        generation += 1
        eventTask?.cancel()
        eventTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        phase = .idle
        activeSessionIDs = []
    }

    func refresh() async {
        guard phase == .connected else { return }
        do {
            async let sessionsTask = api.sessions(server: server)
            async let activeTask = api.activeSessionIDs(server: server)
            let (loaded, active) = try await (sessionsTask, activeTask)
            applySessions(loaded)
            activeSessionIDs = active
            if let selectedSessionID {
                await loadDetail(selectedSessionID, generation: generation)
            }
        } catch {
            let remote = (error as? RemoteError) ?? RemoteError(error.localizedDescription)
            if remote.statusCode == 401 { phase = .unauthorized }
        }
    }

    func select(_ sessionID: String) async {
        selectedSessionID = sessionID
        isDetailVisible = true
        earlierMessagesCursor = nil
        isLoadingEarlier = false
        contextUsage = nil
        messages = cache.loadMessages(sessionID: sessionID)?.map(\.message) ?? []
        inbox = cache.loadInbox(sessionID: sessionID) ?? []
        pendingPermissions = []
        pendingForms = []
        await api.focusSession(sessionID)
        await loadDetail(sessionID, generation: generation)
        await markViewedIfNeeded()
    }

    func setDetailVisible(_ visible: Bool) {
        isDetailVisible = visible
    }

    // MARK: - Session management

    func loadProjects() async {
        guard phase == .connected else { return }
        do { projects = try await api.projects(server: server) }
        catch { sessionActionError = Self.message(error) }
    }

    func setShowsArchived(_ shows: Bool) async {
        showsArchived = shows
        guard shows else { return }
        do { archivedSessions = try await api.archivedSessions(server: server) }
        catch { sessionActionError = Self.message(error) }
    }

    func createSession(directory: String) async -> RemoteSession? {
        let previous = previousModelForNewSession()
        do {
            var created = try await api.createSession(server: server, directory: directory)
            if let previous {
                // 新会话沿用上一次使用的模型；失败也不挡创建，留给电脑默认。
                let variant = previous.variant.flatMap {
                    previous.model.variants.contains($0) ? $0 : nil
                }
                do {
                    try await api.switchModel(
                        server: server, sessionID: created.id,
                        model: previous.model, variant: variant
                    )
                    created.model = previous.model.id
                    created.modelVariant = variant
                } catch {
                    // 创建已经成功，模型沿用服务器的默认值。
                }
            }
            sessions.insert(created, at: 0)
            sessionActionError = nil
            return created
        } catch {
            sessionActionError = Self.message(error)
            return nil
        }
    }

    /// 新会话的模型：优先用最近一次手动切换的模型，否则用最近会话的模型。
    private func previousModelForNewSession() -> (model: RemoteModelInfo, variant: String?)? {
        let storedID = defaults.string(forKey: "feral.remote.lastModel.\(server.id)")
        if let storedID, !storedID.isEmpty,
           let model = models.first(where: { $0.matches(storedID) }) {
            let stored = defaults.string(forKey: "feral.remote.lastModelVariant.\(server.id)") ?? ""
            return (model, stored.isEmpty ? nil : stored)
        }
        guard let last = sessions
            .filter({ $0.model != nil })
            .max(by: { $0.updatedAt < $1.updatedAt }),
            let model = models.first(where: { $0.matches(last.model) })
        else { return nil }
        return (model, last.modelVariant)
    }

    func renameSession(_ session: RemoteSession, title: String) async {
        do {
            try await api.renameSession(server: server, sessionID: session.id, title: title)
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].title = title
            }
            if let index = archivedSessions.firstIndex(where: { $0.id == session.id }) {
                archivedSessions[index].title = title
            }
            sessionActionError = nil
        } catch {
            sessionActionError = Self.message(error)
        }
    }

    func deleteSession(_ session: RemoteSession) async {
        do {
            try await api.deleteSession(server: server, sessionID: session.id)
            removeLocal(session.id)
            sessionActionError = nil
        } catch {
            sessionActionError = Self.message(error)
        }
    }

    func archiveSession(_ session: RemoteSession, archived: Bool) async {
        do {
            try await api.setArchived(server: server, sessionID: session.id, archived: archived)
            if archived {
                sessions.removeAll { $0.id == session.id }
                if showsArchived { archivedSessions.insert(session, at: 0) }
                if selectedSessionID == session.id {
                    selectedSessionID = nil
                    messages = []
                    inbox = []
                }
            } else {
                archivedSessions.removeAll { $0.id == session.id }
                if !sessions.contains(where: { $0.id == session.id }) {
                    sessions.insert(session, at: 0)
                }
            }
            sessionActionError = nil
        } catch {
            sessionActionError = Self.message(error)
        }
    }

    func forkSession(_ session: RemoteSession) async -> RemoteSession? {
        do {
            let forked = try await api.forkSession(server: server, sessionID: session.id)
            sessions.insert(forked, at: 0)
            sessionActionError = nil
            return forked
        } catch {
            sessionActionError = Self.message(error)
            return nil
        }
    }

    func exportSession(_ session: RemoteSession) async -> Data? {
        do {
            sessionActionError = nil
            return try await api.exportSession(server: server, sessionID: session.id)
        } catch {
            sessionActionError = Self.message(error)
            return nil
        }
    }

    func shareMarkdown(for session: RemoteSession) async -> String {
        var lines = ["# \(session.displayTitle)", "", session.directory, ""]
        var source = messages
        if selectedSessionID != session.id {
            source = (try? await api.messages(server: server, sessionID: session.id)) ?? []
        }
        for message in source {
            switch message.role {
            case .user:
                lines += ["## 你", "", message.text, ""]
            case .assistant:
                lines += ["## 助手", "", message.text, ""]
            case .shell:
                lines += ["## Shell", "", "```", message.text, "```", ""]
            case .system:
                lines += [message.text, ""]
            }
        }
        return lines.joined(separator: "\n")
    }

    private func removeLocal(_ id: String) {
        sessions.removeAll { $0.id == id }
        archivedSessions.removeAll { $0.id == id }
        activeSessionIDs.remove(id)
        if selectedSessionID == id {
            selectedSessionID = nil
            messages = []
            inbox = []
            pendingPermissions = []
            pendingForms = []
        }
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }

    // MARK: - Outbox

    func flushOutbox() async {
        guard phase == .connected, !outbox.isEmpty else { return }
        var remaining: [RemoteOutboxItem] = []
        for item in outbox {
            var updated = item
            if !updated.files.isEmpty {
                let directory = updated.directory.isEmpty
                    ? (sessions.first { $0.id == updated.sessionID }?.directory ?? "")
                    : updated.directory
                if !directory.isEmpty {
                    var live: [RemoteFileReference] = []
                    var expired = false
                    for file in updated.files {
                        do {
                            _ = try await api.fileSize(
                                server: server, directory: directory, path: file.path
                            )
                            live.append(file)
                        } catch let error as RemoteError where error.statusCode == 404 {
                            expired = true
                        } catch {
                            live.append(file)
                        }
                    }
                    if live.count != updated.files.count {
                        updated.files = live
                        sendError = "有文件已过期，请重新上传。"
                    }
                    if expired, live.isEmpty, updated.images.isEmpty,
                       updated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // 纯文件消息没有可发的内容：丢掉，避免无限重试。
                        sendError = "文件已过期，请重新上传。"
                        continue
                    }
                }
            }
            do {
                _ = try await api.prompt(
                    server: server, sessionID: updated.sessionID, text: updated.text,
                    images: updated.images, files: updated.files,
                    delivery: updated.delivery, messageID: updated.id
                )
            } catch {
                remaining.append(updated)
            }
        }
        outbox = remaining
        cache.saveOutbox(outbox)
    }

    func retryOutbox(_ id: String) async {
        await flushOutbox()
    }

    func cancelOutbox(_ id: String) {
        outbox.removeAll { $0.id == id }
        cache.saveOutbox(outbox)
    }

    // MARK: - Control surface

    func loadControlCatalog() async {
        guard phase == .connected else { return }
        // 模型目录单独拉：其他目录读失败时 context 上限仍能解析。
        do {
            let loaded = try await api.models(
                server: server, directory: selectedSession?.directory
            )
            // 空结果多半是目录没配上；保留上次成功拉到的目录，别把缓存洗掉。
            if !loaded.isEmpty {
                models = loaded
                cache.saveModels(loaded)
            }
        } catch {
            controlError = Self.message(error)
        }
        do {
            async let loadedCommands = api.commands(server: server)
            async let loadedAgents = api.agents(server: server)
            async let loadedMCP = api.mcpServers(server: server)
            let (commands, agents, mcp) = try await (loadedCommands, loadedAgents, loadedMCP)
            self.commands = commands
            self.agents = agents
            mcpServers = mcp
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func clearSendError() {
        sendError = nil
    }

    func switchModel(_ model: RemoteModelInfo, variant: String? = nil) async {
        guard let sessionID = selectedSessionID else { return }
        let normalized = variant == "default" ? nil : variant
        do {
            try await api.switchModel(
                server: server, sessionID: sessionID, model: model, variant: normalized
            )
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].model = model.id
                sessions[index].modelVariant = normalized
            }
            defaults.set(model.id, forKey: "feral.remote.lastModel.\(server.id)")
            defaults.set(normalized ?? "", forKey: "feral.remote.lastModelVariant.\(server.id)")
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func switchAgent(_ agent: RemoteAgentInfo) async {
        guard let sessionID = selectedSessionID else { return }
        do {
            try await api.switchAgent(server: server, sessionID: sessionID, agent: agent.name)
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].agent = agent.name
            }
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func setMCPConnected(_ serverInfo: RemoteMCPServer, connected: Bool) async {
        do {
            try await api.setMCPConnected(server: server, name: serverInfo.name, connected: connected)
            await loadControlCatalog()
        } catch {
            controlError = Self.message(error)
        }
    }

    /// 加载 @ 提及用的文件列表；与文件浏览器的状态互不影响。
    func loadMentionFiles(directory: String) async {
        do {
            var entries = try await api.listDirectory(
                server: server, directory: directory, path: directory
            ).entries
            let gitignore = server.provider == .kimiCode
                ? (directory as NSString).appendingPathComponent(".gitignore")
                : ".gitignore"
            let rules: [RemoteGitignore.Rule]
            if let text = try? await api.readFile(
                server: server, directory: directory, path: gitignore
            ) {
                rules = RemoteGitignore.parse(text)
            } else {
                rules = []
            }
            entries = entries.filter { entry in
                let path = entry.path.hasPrefix(directory + "/")
                    ? String(entry.path.dropFirst(directory.count + 1))
                    : entry.path
                if RemoteFileTree.isHidden(path: path) { return false }
                guard !rules.isEmpty else { return true }
                return !RemoteGitignore.isIgnored(
                    entry: entry, directory: directory, rules: rules
                )
            }
            mentionFiles = entries
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    /// 文件浏览器用：状态由调用方持有，store 只做请求。
    func listFiles(directory: String, path: String? = nil) async throws -> RemoteFileListing {
        try await api.listDirectory(server: server, directory: directory, path: path ?? directory)
    }

    func readFile(directory: String, path: String) async throws -> String {
        try await api.readFile(server: server, directory: directory, path: path)
    }

    var supportsFileFind: Bool { api.supportsFileFind }

    var supportsFileUpload: Bool {
        guard let tmp = serverInfo?.paths?.tmp else { return false }
        return !tmp.isEmpty
    }

    var supportsRawDownload: Bool { api.supportsFileFind }

    func findFiles(directory: String, limit: Int = 5000) async throws -> [RemoteFileEntry] {
        try await api.findFiles(server: server, directory: directory, query: "", limit: limit)
    }

    func fileSize(directory: String, path: String) async throws -> Int64? {
        try await api.fileSize(server: server, directory: directory, path: path)
    }

    func readFileData(directory: String, path: String) async throws -> Data {
        try await api.readFileData(server: server, directory: directory, path: path)
    }

    func uploadFile(
        directory: String, sourceURL: URL, name: String,
        progress: @escaping (Int64) -> Void
    ) async throws -> String {
        guard let tmp = serverInfo?.paths?.tmp, !tmp.isEmpty else {
            throw RemoteError("这台电脑的 OpenCode 需要更新后才支持上传。")
        }
        return try await api.uploadFile(
            server: server, directory: directory, sourceURL: sourceURL,
            name: name, tmp: tmp, progress: progress
        )
    }

    /// 历史图片点按时才拉取；同一张图只请求一次。
    func loadRemoteImage(messageID: String, imageID: String) async {
        guard let sessionID = selectedSessionID,
              let messageIndex = messages.firstIndex(where: { $0.id == messageID }),
              let imageIndex = messages[messageIndex].images.firstIndex(where: { $0.id == imageID }),
              let ref = messages[messageIndex].images[imageIndex].remote,
              messages[messageIndex].images[imageIndex].data == nil
        else { return }

        let key = "\(ref.sessionID)/\(ref.fileID)"
        if let cached = imageCache[key] {
            messages[messageIndex].images[imageIndex].data = cached
            touchCachedImage(key)
            return
        }
        guard loadingImageKeys.insert(key).inserted else { return }
        defer { loadingImageKeys.remove(key) }

        do {
            let data = try await api.media(
                server: server, sessionID: ref.sessionID, fileID: ref.fileID
            )
            guard selectedSessionID == sessionID,
                  let index = messages.firstIndex(where: { $0.id == messageID }),
                  let image = messages[index].images.firstIndex(where: { $0.id == imageID })
            else { return }
            messages[index].images[image].data = data
            cacheImage(data, key: key)
        } catch {
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
    }

    private func touchCachedImage(_ key: String) {
        imageCacheOrder.removeAll { $0 == key }
        imageCacheOrder.append(key)
    }

    private func cacheImage(_ data: Data, key: String) {
        imageCache[key] = data
        touchCachedImage(key)
        var total = imageCache.values.reduce(0) { $0 + $1.count }
        while total > imageCacheLimit, let oldest = imageCacheOrder.first {
            imageCacheOrder.removeFirst()
            total -= imageCache.removeValue(forKey: oldest)?.count ?? 0
        }
    }

    func loadShells() async {
        guard let session = selectedSession else { return }
        do {
            shells = try await api.runningShells(server: server, directory: session.directory)
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func loadShellOutput(_ shellID: String) async {
        guard let session = selectedSession else { return }
        do {
            shellOutputs[shellID] = try await api.shellOutput(
                server: server, directory: session.directory, shellID: shellID
            )
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func stopShell(_ shellID: String) async {
        guard let session = selectedSession else { return }
        do {
            try await api.stopShell(server: server, directory: session.directory, shellID: shellID)
            shells.removeAll { $0.id == shellID }
            shellOutputs[shellID] = nil
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func loadJobs() async {
        guard let sessionID = selectedSessionID else { return }
        do {
            jobs = try await api.runningJobs(server: server, sessionID: sessionID)
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    func cancelJob(_ jobID: String) async {
        do {
            try await api.cancelJob(server: server, jobID: jobID)
            jobs.removeAll { $0.id == jobID }
            controlError = nil
        } catch {
            controlError = Self.message(error)
        }
    }

    // MARK: - Composer

    func send(
        _ text: String, images: [RemoteImage] = [],
        files: [RemoteFileReference] = [], delivery: RemoteDelivery? = nil,
        onUserMessageAppended: ((String) -> Void)? = nil
    ) async {
        guard let sessionID = selectedSessionID else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        let messageID = "msg_" + UUID().uuidString
        messages.append(RemoteMessage(
            id: messageID, role: .user, text: trimmed,
            status: .sending, images: images, files: files
        ))
        // 先在界面上钉住这条消息，再发网络；prompt 可能要等一会儿。
        onUserMessageAppended?(messageID)
        sendError = nil
        do {
            let receipt = try await api.prompt(
                server: server, sessionID: sessionID, text: trimmed,
                images: images, files: files, delivery: delivery, messageID: messageID
            )
            if let index = messages.firstIndex(where: { $0.id == messageID }) {
                messages[index].status = .sent
            }
            if receipt.status == .queued, !inbox.contains(where: { $0.id == receipt.promptID }) {
                inbox.append(RemoteInboxItem(
                    id: receipt.promptID,
                    sessionID: sessionID,
                    text: trimmed,
                    delivery: delivery ?? .queue,
                    isCompaction: false
                ))
            }
        } catch {
            let remote = (error as? RemoteError) ?? RemoteError(error.localizedDescription)
            if let index = messages.firstIndex(where: { $0.id == messageID }) {
                messages[index].status = .failed(remote.message)
            }
            outbox.append(RemoteOutboxItem(
                id: messageID, sessionID: sessionID, text: trimmed,
                delivery: delivery ?? .queue, images: images, files: files,
                directory: selectedSession?.directory ?? ""
            ))
            cache.saveOutbox(outbox)
            sendError = remote.message
        }
    }

    func stop() async {
        guard let sessionID = selectedSessionID else { return }
        do {
            try await api.interrupt(server: server, sessionID: sessionID)
        } catch {
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
    }

    func cancelInbox(_ inputID: String) async {
        guard let item = inbox.first(where: { $0.id == inputID }) else { return }
        let sessionID = item.sessionID.isEmpty ? (selectedSessionID ?? "") : item.sessionID
        guard !sessionID.isEmpty else { return }
        do {
            try await api.cancelInbox(server: server, sessionID: sessionID, inputID: inputID)
            inbox.removeAll { $0.id == inputID }
        } catch {
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
    }

    func markViewedIfNeeded() async {
        guard isDetailVisible, phase == .connected, let sessionID = selectedSessionID,
              let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let idle = sessions[index].idleMilliseconds,
              idle > (sessions[index].viewedMilliseconds ?? 0)
        else { return }
        do {
            try await api.markViewed(server: server, sessionID: sessionID, idle: idle)
            if let current = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[current].viewedMilliseconds = max(sessions[current].viewedMilliseconds ?? 0, idle)
            }
        } catch {
            // 回执失败不影响阅读；下次打开或重连再试。
        }
    }

    // MARK: - Events

    func handle(_ event: RemoteEvent) {
        switch event {
        case .connected:
            phase = .connected
            retryAttempt = 0
            Task { [weak self] in
                guard let self else { return }
                await self.api.focusSession(self.selectedSessionID)
            }
        case let .executionStarted(sessionID):
            activeSessionIDs.insert(sessionID)
            touch(sessionID)
        case let .executionEnded(sessionID):
            activeSessionIDs.remove(sessionID)
            touch(sessionID)
            Task { [weak self] in
                await self?.refresh()
                await self?.markViewedIfNeeded()
            }
        case let .textDelta(sessionID, messageID, _, delta):
            guard sessionID == selectedSessionID else { return }
            updateMessage(sessionID: sessionID, messageID: messageID) { message in
                message.text += delta
            }
        case let .reasoningDelta(sessionID, messageID, _, delta):
            guard sessionID == selectedSessionID else { return }
            updateMessage(sessionID: sessionID, messageID: messageID) { message in
                message.reasoning += delta
            }
        case let .tool(sessionID, messageID, toolID, name, status, output, input):
            guard sessionID == selectedSessionID else { return }
            updateMessage(sessionID: sessionID, messageID: messageID) { message in
                if let index = message.tools.firstIndex(where: { $0.id == toolID }) {
                    message.tools[index].status = status
                    if let name { message.tools[index].name = name }
                    if let output { message.tools[index].output = output }
                    if let input { message.tools[index].input = input }
                } else {
                    message.tools.append(RemoteTool(
                        id: toolID,
                        name: name ?? "工具",
                        status: status,
                        input: input,
                        output: output
                    ))
                }
            }
        case let .sessionRenamed(sessionID, title):
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].title = title
            }
        case let .sessionMoved(sessionID, directory):
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].directory = directory
            }
        case let .sessionDeleted(sessionID):
            sessions.removeAll { $0.id == sessionID }
            activeSessionIDs.remove(sessionID)
            if selectedSessionID == sessionID {
                selectedSessionID = nil
                messages = []
                inbox = []
            }
        case let .sessionArchived(sessionID):
            sessions.removeAll { $0.id == sessionID }
        case let .sessionUnarchived(sessionID), let .sessionCreated(sessionID), let .sessionForked(sessionID):
            _ = sessionID
            refreshSoon()
        case let .sessionViewed(sessionID, idle):
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].viewedMilliseconds = max(sessions[index].viewedMilliseconds ?? 0, idle)
            }
        case let .inboxEnqueued(item):
            guard item.sessionID.isEmpty || item.sessionID == selectedSessionID else { return }
            if !inbox.contains(where: { $0.id == item.id }) {
                inbox.append(item)
            }
        case let .inboxDelivered(sessionID, inputID), let .inboxCancelled(sessionID, inputID):
            guard sessionID == selectedSessionID else { return }
            inbox.removeAll { $0.id == inputID }
        case let .inboxDeliveryChanged(sessionID, inputID, delivery):
            guard sessionID == selectedSessionID else { return }
            if let index = inbox.firstIndex(where: { $0.id == inputID }) {
                inbox[index].delivery = delivery
            }
        case let .permissionReplied(sessionID, requestID):
            if let requestID { pendingPermissions.removeAll { $0.id == requestID } }
            Task { [weak self] in await self?.clearAttention(sessionID) }
            refreshPendingSoon()
        case let .formReplied(sessionID, formID), let .formCancelled(sessionID, formID):
            if let formID { pendingForms.removeAll { $0.id == formID } }
            Task { [weak self] in await self?.clearAttention(sessionID) }
            refreshPendingSoon()
        case let .permissionAsked(sessionID), let .formCreated(sessionID):
            Task { [weak self] in await self?.markAttention(sessionID) }
            refreshPendingSoon()
        case let .snapshot(sessionID, snapshot, hasMore):
            guard sessionID == selectedSessionID else { return }
            mergeDetail(snapshot)
            if !hasMore { earlierMessagesCursor = nil }
            cache.saveMessages(messages, sessionID: sessionID)
        case let .contextUsage(usage):
            contextUsage = usage
        case let .tasks(sessionID, shells, jobs):
            guard sessionID == selectedSessionID else { return }
            self.shells = shells
            self.jobs = jobs
        case let .agentState(sessionID, model, _, _):
            guard let model, let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
            sessions[index].model = model
        case .ignored:
            break
        }
    }

    // MARK: - Session refresh

    private func chooseAddress() async throws -> (String, RemoteServerInfo) {
        let candidates = server.candidateURLs
        guard !candidates.isEmpty else { throw RemoteError("服务器地址无效。") }
        return try await withThrowingTaskGroup(of: (String, RemoteServerInfo).self) { group in
            for address in candidates {
                group.addTask { [api, server] in
                    let info = try await api.info(server: server, url: address)
                    return (address, info)
                }
            }
            var last: (any Error)?
            while let result = await group.nextResult() {
                switch result {
                case let .success(value):
                    group.cancelAll()
                    return value
                case let .failure(error):
                    last = error
                }
            }
            throw last ?? RemoteError("无法连接这台电脑。")
        }
    }

    private func startEvents(generation: Int) {
        eventTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in api.events(server: server) {
                    if Task.isCancelled || generation != self.generation { return }
                    handle(event)
                }
                if generation == self.generation {
                    streamEnded(RemoteError("事件流已断开。"))
                }
            } catch {
                if generation == self.generation, !Task.isCancelled {
                    streamEnded((error as? RemoteError) ?? RemoteError(error.localizedDescription))
                }
            }
        }
    }

    private func streamEnded(_ error: RemoteError) {
        guard phase == .connected || phase == .connecting else {
            scheduleReconnect()
            return
        }
        if error.statusCode == 401 {
            phase = .unauthorized
        } else {
            phase = .disconnected(error.message)
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard isVisible, reconnectTask == nil else { return }
        let delays: [TimeInterval] = [1, 2, 4, 8, 15]
        let delay = delays[min(retryAttempt, delays.count - 1)]
        retryAttempt += 1
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            await sleep(delay)
            guard !Task.isCancelled else { return }
            reconnectTask = nil
            await connect()
        }
    }

    private func loadDetail(_ sessionID: String, generation: Int) async {
        do {
            let page = try await api.messagesPage(
                server: server, sessionID: sessionID, cursor: nil
            )
            guard generation == self.generation, selectedSessionID == sessionID else { return }
            mergeDetail(page.messages)
            updateCursor(page.nextCursor)
            contextUsage = page.contextUsage
            cache.saveMessages(messages, sessionID: sessionID)
        } catch {
            guard generation == self.generation else { return }
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
        await refreshInbox(sessionID, generation: generation)
        await refreshPending(generation: generation)
    }

    /// 最新一页是权威的；已经手动加载的更早消息保留在前面。
    private func mergeDetail(_ fresh: [RemoteMessage]) {
        guard !messages.isEmpty else {
            messages = fresh
            return
        }
        let freshIDs = Set(fresh.map(\.id))
        let older = messages.prefix { !freshIDs.contains($0.id) }
        // 完全没有交集（历史整个翻页过去了）时以服务端为准。
        if older.count == messages.count {
            messages = fresh
            return
        }
        // 保留下方新到、但这一页 REST/快照还没覆盖到的消息。
        let trailing = messages.reversed().prefix { !freshIDs.contains($0.id) }.reversed()
        messages = Array(older) + fresh + Array(trailing)
    }

    /// Kimi 的数字游标只后退；OpenCode 保持原来的覆盖行为。
    private func updateCursor(_ next: String?) {
        if api.cursorIsNumericOrdinal {
            earlierMessagesCursor = RemoteCursor.min(earlierMessagesCursor, next, numeric: true)
        } else {
            earlierMessagesCursor = next
        }
    }

    /// 往前翻一页历史；条目按 id 去重后插到最前面。
    func loadEarlierMessages() async {
        guard !isLoadingEarlier,
              let cursor = earlierMessagesCursor,
              let sessionID = selectedSessionID
        else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        do {
            let page = try await api.messagesPage(
                server: server, sessionID: sessionID, cursor: cursor
            )
            guard selectedSessionID == sessionID else { return }
            let known = Set(messages.map(\.id))
            messages.insert(contentsOf: page.messages.filter { !known.contains($0.id) }, at: 0)
            updateCursor(page.nextCursor)
            cache.saveMessages(messages, sessionID: sessionID)
        } catch {
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
    }

    private func refreshInbox(_ sessionID: String, generation: Int) async {
        guard let loaded = try? await api.inbox(server: server, sessionID: sessionID),
              generation == self.generation, selectedSessionID == sessionID
        else { return }
        inbox = loaded
        cache.saveInbox(loaded, sessionID: sessionID)
    }

    private func refreshPending(generation: Int) async {
        guard let targetID = selectedSessionID,
              let session = selectedSession,
              generation == self.generation
        else { return }
        let requests: RemotePendingRequests
        do {
            requests = try await api.pendingRequests(server: server, sessionID: targetID, directory: session.directory)
        } catch {
            guard generation == self.generation, selectedSessionID == targetID else { return }
            pendingError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
            return
        }
        guard generation == self.generation, selectedSessionID == targetID else { return }

        var permissions: [RemotePermissionRequest] = []
        for request in requests.permissions {
            let root = await rootSessionID(for: request.sessionID)
            // lineage 查不到时 fail open：宁可多显示一张卡，也不能把根任务静默卡死。
            if root == nil || root == targetID {
                permissions.append(request)
            }
        }
        var forms: [RemoteFormRequest] = []
        for form in requests.forms {
            let formRoot = await rootSessionID(for: form.sessionID)
            if form.isGlobal || formRoot == nil || formRoot == targetID {
                forms.append(form)
            }
        }
        guard generation == self.generation, selectedSessionID == targetID else { return }
        pendingPermissions = permissions
        pendingForms = forms
        pendingError = nil
        if permissions.isEmpty && forms.isEmpty {
            attentionSessionIDs.remove(targetID)
        } else {
            attentionSessionIDs.insert(targetID)
        }
    }

    private func markAttention(_ sessionID: String) async {
        let root = await rootSessionID(for: sessionID) ?? sessionID
        attentionSessionIDs.insert(root)
    }

    private func clearAttention(_ sessionID: String) async {
        let root = await rootSessionID(for: sessionID) ?? sessionID
        attentionSessionIDs.remove(root)
    }

    func replyPermission(
        _ request: RemotePermissionRequest,
        decision: RemotePermissionDecision,
        message: String? = nil
    ) async {
        do {
            try await api.replyPermission(
                server: server, sessionID: request.sessionID, requestID: request.id,
                decision: decision, message: message
            )
            pendingPermissions.removeAll { $0.id == request.id }
        } catch let error as RemoteError {
            if error.statusCode == 409 {
                sendError = "已在别处处理。"
                await refreshPending(generation: generation)
            } else {
                sendError = error.message
            }
        } catch {
            sendError = error.localizedDescription
        }
    }

    func replyForm(_ form: RemoteFormRequest, answer: [String: RemoteFormValue]) async {
        do {
            try await api.replyForm(
                server: server, sessionID: form.sessionID, formID: form.id, answer: answer
            )
            pendingForms.removeAll { $0.id == form.id }
        } catch let error as RemoteError {
            if error.statusCode == 409 {
                sendError = "已在别处处理。"
                await refreshPending(generation: generation)
            } else {
                sendError = error.message
            }
        } catch {
            sendError = error.localizedDescription
        }
    }

    func cancelForm(_ form: RemoteFormRequest) async {
        do {
            try await api.cancelForm(server: server, sessionID: form.sessionID, formID: form.id)
            pendingForms.removeAll { $0.id == form.id }
        } catch {
            sendError = ((error as? RemoteError) ?? RemoteError(error.localizedDescription)).message
        }
    }

    private func refreshSoon() {
        Task { [weak self] in
            await self?.refresh()
        }
    }

    private func refreshPendingSoon() {
        Task { [weak self] in
            guard let self else { return }
            await refreshPending(generation: generation)
        }
    }

    private static func sessionOrder(pinned: Set<String>) -> (RemoteSession, RemoteSession) -> Bool {
        { a, b in
            let ap = pinned.contains(a.id), bp = pinned.contains(b.id)
            if ap != bp { return ap }
            return a.updatedAt > b.updatedAt
        }
    }

    private func applySessions(_ loaded: [RemoteSession]) {
        sessions = loaded.sorted(by: Self.sessionOrder(pinned: pinnedSessionIDs))
        parentIDs = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0.parentID) })
    }

    private func touch(_ sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].updatedAt = Date()
        sessions.sort { $0.updatedAt > $1.updatedAt }
    }

    private func updateMessage(
        sessionID: String,
        messageID: String,
        _ update: (inout RemoteMessage) -> Void
    ) {
        if let index = messages.firstIndex(where: { $0.id == messageID }) {
            update(&messages[index])
        } else {
            var message = RemoteMessage(id: messageID, role: .assistant)
            update(&message)
            messages.append(message)
        }
    }

    /// 沿 parentID 找到根 session；查不到 lineage 时返回 nil，由调用方 fail open。
    func rootSessionID(for sessionID: String) async -> String? {
        if sessionID == "global" { return "global" }
        var current = sessionID
        var visited: Set<String> = []
        while visited.insert(current).inserted {
            if let parent = parentIDs[current] ?? nil {
                current = parent
                continue
            }
            if parentIDs.keys.contains(current) { return current }
            guard let session = try? await api.session(server: server, id: current) else {
                return nil
            }
            parentIDs[current] = session.parentID
            if let parent = session.parentID {
                current = parent
                continue
            }
            return current
        }
        return current
    }
}
