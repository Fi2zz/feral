import Foundation

@testable import Feral

/// 可替换每个远程调用的测试替身。默认全部失败，用例只覆盖自己关心的调用。
final class FakeRemoteAPI: RemoteAPI, @unchecked Sendable {
    var infoHandler: (RemoteServer, String) async throws -> RemoteServerInfo = { _, _ in
        throw RemoteError("no info")
    }
    var redeemHandler: (OpenCodePairingLink) async throws -> RemoteServer = { _ in
        throw RemoteError("no redeem")
    }
    var sessionsHandler: (RemoteServer) async throws -> [RemoteSession] = { _ in [] }
    var sessionsPageHandler: (
        (RemoteServer, String?, Int) async throws -> (items: [RemoteSession], nextCursor: String?)
    )?
    var searchSessionsHandler: (RemoteServer, String) async throws -> [RemoteSession] = { _, _ in [] }
    var archivedSessionsHandler: (RemoteServer) async throws -> [RemoteSession] = { _ in [] }
    var childSessionsHandler: (RemoteServer, String) async throws -> [RemoteSession] = { _, _ in [] }
    var projectsHandler: (RemoteServer) async throws -> [RemoteProject] = { _ in [] }
    var createSessionHandler: (RemoteServer, String) async throws -> RemoteSession = { _, _ in
        throw RemoteError("no create")
    }
    var renameSessionHandler: (RemoteServer, String, String) async throws -> Void = { _, _, _ in }
    var deleteSessionHandler: (RemoteServer, String) async throws -> Void = { _, _ in }
    var archiveSessionHandler: (RemoteServer, String, Bool) async throws -> Void = { _, _, _ in }
    var forkSessionHandler: (RemoteServer, String) async throws -> RemoteSession = { _, _ in
        throw RemoteError("no fork")
    }
    var exportSessionHandler: (RemoteServer, String) async throws -> Data = { _, _ in Data() }
    var commandsHandler: (RemoteServer) async throws -> [RemoteCommand] = { _ in [] }
    var modelsHandler: (RemoteServer, String?) async throws -> [RemoteModelInfo] = { _, _ in [] }
    var agentsHandler: (RemoteServer) async throws -> [RemoteAgentInfo] = { _ in [] }
    var switchModelHandler: (RemoteServer, String, RemoteModelInfo, String?) async throws -> Void = { _, _, _, _ in }
    var switchAgentHandler: (RemoteServer, String, String) async throws -> Void = { _, _, _ in }
    var mcpServersHandler: (RemoteServer) async throws -> [RemoteMCPServer] = { _ in [] }
    var setMCPHandler: (RemoteServer, String, Bool) async throws -> Void = { _, _, _ in }
    var listDirectoryHandler: (RemoteServer, String, String?) async throws -> RemoteFileListing = { _, _, _ in
        RemoteFileListing(directory: "/", entries: [])
    }
    var readFileHandler: (RemoteServer, String, String) async throws -> String = { _, _, _ in "" }
    var supportsFileFind = false
    var supportsRawDownload = false
    var supportsTurnDiff = false
    var sessionDiffHandler: (RemoteServer, String, String) async throws -> [String] = { _, _, _ in [] }
    var findFilesHandler: (RemoteServer, String, String, Int) async throws -> [RemoteFileEntry] = { _, _, _, _ in [] }
    var fileSizeHandler: (RemoteServer, String, String) async throws -> Int64? = { _, _, _ in nil }
    var readFileDataHandler: (RemoteServer, String, String) async throws -> Data = { _, _, _ in Data() }
    var uploadFileHandler: (
        RemoteServer, String, URL, String, String, (Int64) -> Void
    ) async throws -> String = { _, _, _, _, _, _ in
        throw RemoteError("no upload")
    }
    var uploadPromptAttachmentHandler: (RemoteServer, URL, String, String) async throws -> RemoteUploadedFile = { _, _, _, _ in
        throw RemoteError("no prompt upload")
    }
    private(set) var findFilesCalls: [(directory: String, query: String, limit: Int)] = []
    var shellsHandler: (RemoteServer, String) async throws -> [RemoteShell] = { _, _ in [] }
    var shellOutputHandler: (RemoteServer, String, String) async throws -> String = { _, _, _ in "" }
    var stopShellHandler: (RemoteServer, String, String) async throws -> Void = { _, _, _ in }
    var jobsHandler: (RemoteServer, String) async throws -> [RemoteJob] = { _, _ in [] }
    var cancelJobHandler: (RemoteServer, String) async throws -> Void = { _, _ in }
    var sessionHandler: (RemoteServer, String) async throws -> RemoteSession = { _, _ in
        throw RemoteError("no session")
    }
    var activeHandler: (RemoteServer) async throws -> Set<String> = { _ in [] }
    var messagesHandler: (RemoteServer, String, String?) async throws -> RemoteMessagesPage = { _, _, _ in
        RemoteMessagesPage(messages: [])
    }
    var messageHandler: (RemoteServer, String, String) async throws -> RemoteMessage? = { _, _, _ in nil }
    var inboxHandler: (RemoteServer, String) async throws -> [RemoteInboxItem] = { _, _ in [] }
    var cancelInboxHandler: (RemoteServer, String, String) async throws -> Void = { _, _, _ in }
    var promptRequestHandler: ((RemotePromptRequest) async throws -> RemotePromptReceipt)?
    var promptHandler: (
        RemoteServer, String, String, [RemoteImage], [RemoteFileReference],
        RemoteDelivery?, String
    ) async throws -> RemotePromptReceipt = { _, _, _, _, _, _, messageID in
        RemotePromptReceipt(promptID: messageID, userMessageID: nil, status: .running)
    }
    var mediaHandler: (RemoteServer, String, String) async throws -> Data = { _, _, _ in
        throw RemoteError("no media")
    }
    var interruptHandler: (RemoteServer, String) async throws -> Void = { _, _ in }
    var viewedHandler: (RemoteServer, String, Int64) async throws -> Void = { _, _, _ in }
    var pendingHandler: (RemoteServer, String, String) async throws -> RemotePendingRequests = { _, _, _ in .init() }
    var replyPermissionHandler: (RemoteServer, String, String, RemotePermissionDecision, String?) async throws -> Void = { _, _, _, _, _ in }
    var replyFormHandler: (RemoteServer, String, String, [String: RemoteFormValue]) async throws -> Void = { _, _, _, _ in }
    var cancelFormHandler: (RemoteServer, String, String) async throws -> Void = { _, _, _ in }
    var eventsHandler: (RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error> = { _ in
        AsyncThrowingStream { $0.finish() }
    }

    private let infoCallsLock = NSLock()
    private var infoCallsStorage: [(server: RemoteServer, url: String)] = []
    var infoCalls: [(server: RemoteServer, url: String)] {
        infoCallsLock.lock()
        defer { infoCallsLock.unlock() }
        return infoCallsStorage
    }
    private(set) var activeCalls: [RemoteServer] = []
    var promptCalls: [(
        sessionID: String, text: String, images: [RemoteImage],
        files: [RemoteFileReference], delivery: RemoteDelivery?, messageID: String
    )] = []
    private(set) var mediaCalls: [(sessionID: String, fileID: String)] = []
    private(set) var viewedCalls: [(sessionID: String, idle: Int64)] = []
    private(set) var pendingCalls: [String] = []
    private(set) var sessionCalls: [String] = []
    private(set) var messagesCalls: [String] = []
    private(set) var sessionDiffCalls: [(sessionID: String, from: String)] = []
    private(set) var childSessionsCalls: [String] = []
    private(set) var interruptCalls: [String] = []

    func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo {
        recordInfoCall(server: server, url: url)
        return try await infoHandler(server, url)
    }

    private func recordInfoCall(server: RemoteServer, url: String) {
        infoCallsLock.lock()
        infoCallsStorage.append((server, url))
        infoCallsLock.unlock()
    }

    func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer {
        try await redeemHandler(link)
    }

    private(set) var sessionsCalls = 0
    private(set) var sessionsPageCalls: [String?] = []
    private(set) var eventsCalls = 0
    private(set) var messagesCallsLock = NSLock()

    func sessions(server: RemoteServer) async throws -> [RemoteSession] {
        sessionsCalls += 1
        return try await sessionsHandler(server)
    }

    func sessionsPage(
        server: RemoteServer, cursor: String?, pageSize: Int
    ) async throws -> (items: [RemoteSession], nextCursor: String?) {
        sessionsPageCalls.append(cursor)
        guard let sessionsPageHandler else {
            return (try await sessionsHandler(server), nil)
        }
        return try await sessionsPageHandler(server, cursor, pageSize)
    }

    func archivedSessions(server: RemoteServer) async throws -> [RemoteSession] {
        try await archivedSessionsHandler(server)
    }

    func childSessions(server: RemoteServer, parentID: String) async throws -> [RemoteSession] {
        childSessionsCalls.append(parentID)
        return try await childSessionsHandler(server, parentID)
    }

    func searchSessions(server: RemoteServer, query: String) async throws -> [RemoteSession] {
        try await searchSessionsHandler(server, query)
    }

    func projects(server: RemoteServer) async throws -> [RemoteProject] {
        try await projectsHandler(server)
    }

    func createSession(server: RemoteServer, directory: String) async throws -> RemoteSession {
        try await createSessionHandler(server, directory)
    }

    func renameSession(server: RemoteServer, sessionID: String, title: String) async throws {
        try await renameSessionHandler(server, sessionID, title)
    }

    func deleteSession(server: RemoteServer, sessionID: String) async throws {
        try await deleteSessionHandler(server, sessionID)
    }

    func setArchived(server: RemoteServer, sessionID: String, archived: Bool) async throws {
        try await archiveSessionHandler(server, sessionID, archived)
    }

    func forkSession(server: RemoteServer, sessionID: String) async throws -> RemoteSession {
        try await forkSessionHandler(server, sessionID)
    }

    func exportSession(server: RemoteServer, sessionID: String) async throws -> Data {
        try await exportSessionHandler(server, sessionID)
    }

    func commands(server: RemoteServer) async throws -> [RemoteCommand] {
        try await commandsHandler(server)
    }

    func models(server: RemoteServer, directory: String?) async throws -> [RemoteModelInfo] {
        try await modelsHandler(server, directory)
    }

    func agents(server: RemoteServer) async throws -> [RemoteAgentInfo] {
        try await agentsHandler(server)
    }

    func switchModel(
        server: RemoteServer, sessionID: String, model: RemoteModelInfo, variant: String?
    ) async throws {
        try await switchModelHandler(server, sessionID, model, variant)
    }

    func switchAgent(server: RemoteServer, sessionID: String, agent: String) async throws {
        try await switchAgentHandler(server, sessionID, agent)
    }

    var setSwarmModeHandler: (RemoteServer, String, Bool) async throws -> RemoteSwarmModeState? = { _, _, enabled in
        RemoteSwarmModeState(enabled: enabled, revision: nil)
    }

    func setSwarmMode(server: RemoteServer, sessionID: String, enabled: Bool) async throws -> RemoteSwarmModeState? {
        try await setSwarmModeHandler(server, sessionID, enabled)
    }

    var browseDirectoriesHandler: (RemoteServer, String?) async throws -> RemoteDirectoryPage = { _, path in
        RemoteDirectoryPage(path: path ?? "/Users/fitz", parentPath: nil, entries: [])
    }

    func browseDirectories(server: RemoteServer, path: String?) async throws -> RemoteDirectoryPage {
        try await browseDirectoriesHandler(server, path)
    }

    var createDirectoryHandler: (RemoteServer, String) async throws -> String = { _, path in path }

    func createDirectory(server: RemoteServer, path: String) async throws -> String {
        try await createDirectoryHandler(server, path)
    }

    var registerProjectHandler: (RemoteServer, String, String?) async throws -> RemoteProject = { _, root, name in
        RemoteProject(id: "wp_\(root)", name: name ?? "", directory: root)
    }

    func registerProject(server: RemoteServer, root: String, name: String?) async throws -> RemoteProject {
        try await registerProjectHandler(server, root, name)
    }

    func mcpServers(server: RemoteServer) async throws -> [RemoteMCPServer] {
        try await mcpServersHandler(server)
    }

    func setMCPConnected(server: RemoteServer, name: String, connected: Bool) async throws {
        try await setMCPHandler(server, name, connected)
    }

    func listDirectory(server: RemoteServer, directory: String, path: String?) async throws -> RemoteFileListing {
        try await listDirectoryHandler(server, directory, path)
    }

    func readFile(server: RemoteServer, directory: String, path: String) async throws -> String {
        try await readFileHandler(server, directory, path)
    }

    func findFiles(
        server: RemoteServer, directory: String, query: String, limit: Int
    ) async throws -> [RemoteFileEntry] {
        findFilesCalls.append((directory, query, limit))
        return try await findFilesHandler(server, directory, query, limit)
    }

    func fileSize(server: RemoteServer, directory: String, path: String) async throws -> Int64? {
        try await fileSizeHandler(server, directory, path)
    }

    func readFileData(server: RemoteServer, directory: String, path: String) async throws -> Data {
        try await readFileDataHandler(server, directory, path)
    }

    func uploadFile(
        server: RemoteServer, directory: String, sourceURL: URL, name: String,
        tmp: String, progress: @escaping (Int64) -> Void
    ) async throws -> String {
        try await uploadFileHandler(server, directory, sourceURL, name, tmp, progress)
    }

    func uploadPromptAttachment(
        server: RemoteServer, sourceURL: URL, name: String, mime: String
    ) async throws -> RemoteUploadedFile {
        try await uploadPromptAttachmentHandler(server, sourceURL, name, mime)
    }

    func runningShells(server: RemoteServer, directory: String) async throws -> [RemoteShell] {
        try await shellsHandler(server, directory)
    }

    func shellOutput(server: RemoteServer, directory: String, shellID: String) async throws -> String {
        try await shellOutputHandler(server, directory, shellID)
    }

    func stopShell(server: RemoteServer, directory: String, shellID: String) async throws {
        try await stopShellHandler(server, directory, shellID)
    }

    func runningJobs(server: RemoteServer, sessionID: String) async throws -> [RemoteJob] {
        try await jobsHandler(server, sessionID)
    }

    func cancelJob(server: RemoteServer, jobID: String) async throws {
        try await cancelJobHandler(server, jobID)
    }

    func session(server: RemoteServer, id: String) async throws -> RemoteSession {
        sessionCalls.append(id)
        return try await sessionHandler(server, id)
    }

    func activeSessionIDs(server: RemoteServer) async throws -> Set<String> {
        activeCalls.append(server)
        return try await activeHandler(server)
    }

    func messagesPage(server: RemoteServer, sessionID: String, cursor: String?) async throws -> RemoteMessagesPage {
        messagesCalls.append(sessionID)
        return try await messagesHandler(server, sessionID, cursor)
    }

    func message(server: RemoteServer, sessionID: String, messageID: String) async throws -> RemoteMessage? {
        try await messageHandler(server, sessionID, messageID)
    }

    func sessionDiffFiles(
        server: RemoteServer, sessionID: String, from userMessageID: String
    ) async throws -> [String] {
        sessionDiffCalls.append((sessionID, userMessageID))
        return try await sessionDiffHandler(server, sessionID, userMessageID)
    }

    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem] {
        try await inboxHandler(server, sessionID)
    }

    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws {
        try await cancelInboxHandler(server, sessionID, inputID)
    }

    func prompt(_ request: RemotePromptRequest) async throws -> RemotePromptReceipt {
        if let promptRequestHandler { return try await promptRequestHandler(request) }
        return try await prompt(
            server: request.server, sessionID: request.sessionID, text: request.text,
            images: request.images, files: request.files,
            delivery: request.delivery, messageID: request.messageID
        )
    }

    func prompt(
        server: RemoteServer, sessionID: String, text: String,
        images: [RemoteImage], files: [RemoteFileReference],
        delivery: RemoteDelivery?, messageID: String
    ) async throws -> RemotePromptReceipt {
        promptCalls.append((sessionID, text, images, files, delivery, messageID))
        return try await promptHandler(server, sessionID, text, images, files, delivery, messageID)
    }

    func media(server: RemoteServer, sessionID: String, fileID: String) async throws -> Data {
        mediaCalls.append((sessionID, fileID))
        return try await mediaHandler(server, sessionID, fileID)
    }

    func interrupt(server: RemoteServer, sessionID: String) async throws {
        interruptCalls.append(sessionID)
        try await interruptHandler(server, sessionID)
    }

    func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws {
        viewedCalls.append((sessionID, idle))
        try await viewedHandler(server, sessionID, idle)
    }

    func pendingRequests(server: RemoteServer, sessionID: String, directory: String) async throws -> RemotePendingRequests {
        pendingCalls.append(directory)
        return try await pendingHandler(server, sessionID, directory)
    }

    func replyPermission(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?
    ) async throws {
        try await replyPermissionHandler(server, sessionID, requestID, decision, message)
    }

    func replyForm(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue]
    ) async throws {
        try await replyFormHandler(server, sessionID, formID, answer)
    }

    func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws {
        try await cancelFormHandler(server, sessionID, formID)
    }

    func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error> {
        eventsCalls += 1
        return eventsHandler(server)
    }

    private(set) var stopLiveCalls = 0
    var stopLiveDelayMilliseconds = 0
    private(set) var stopLiveFinished = false

    func stopLive() async {
        stopLiveCalls += 1
        if stopLiveDelayMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(stopLiveDelayMilliseconds))
        }
        stopLiveFinished = true
    }
}
