import Foundation
import Testing
@testable import KimiKit

private final class K2AuthCredentialStore: KimiCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: KimiCredential?
    private(set) var clearCount = 0
    private(set) var saveCount = 0

    init(_ initial: KimiCredential? = nil) {
        stored = initial
    }

    var credential: KimiCredential? { lock.withLock { stored } }

    func load() throws -> KimiCredential? {
        lock.withLock { stored }
    }

    func save(_ credential: KimiCredential) throws {
        lock.withLock {
            stored = credential
            saveCount += 1
        }
    }

    func clear() throws {
        lock.withLock {
            stored = nil
            clearCount += 1
        }
    }
}

private final class GatedAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var body: Data
    }

    private let lock = NSLock()
    private var nextRefreshID = 0
    private var pendingRefreshes: [Int: CheckedContinuation<Reply, Never>] = [:]
    private var deviceReplies: [String: Reply] = [:]
    private let stream: AsyncStream<Int>
    private let streamContinuation: AsyncStream<Int>.Continuation

    init() {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        self.stream = stream
        self.streamContinuation = continuation
    }

    var refreshStarted: AsyncStream<Int> { stream }

    deinit {
        let remaining: [CheckedContinuation<Reply, Never>] = lock.withLock {
            let all = Array(pendingRefreshes.values)
            pendingRefreshes.removeAll()
            return all
        }
        for cont in remaining {
            cont.resume(returning: Reply(status: 500, body: Data()))
        }
        streamContinuation.finish()
    }

    func setDeviceReply(deviceCode: String, status: Int = 200, body: String) {
        lock.withLock {
            deviceReplies[deviceCode] = Reply(status: status, body: Data(body.utf8))
        }
    }

    func releaseRefresh(id: Int, status: Int, body: String) {
        let cont = lock.withLock { pendingRefreshes.removeValue(forKey: id) }
        cont?.resume(returning: Reply(status: status, body: Data(body.utf8)))
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        try await postFormWithStatus(
            path: path, fields: fields, headers: headers, allowErrorStatus: allowErrorStatus
        ).0
    }

    func postFormWithStatus(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> (Data, Int) {
        _ = path
        _ = headers
        _ = allowErrorStatus
        if let deviceCode = fields["device_code"] {
            let reply = lock.withLock { () -> Reply in
                deviceReplies[deviceCode] ?? Reply(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
            }
            return (reply.body, reply.status)
        }

        let id: Int = lock.withLock {
            nextRefreshID += 1
            return nextRefreshID
        }
        let reply: Reply = await withCheckedContinuation { cont in
            lock.withLock { pendingRefreshes[id] = cont }
            streamContinuation.yield(id)
        }
        return (reply.body, reply.status)
    }
}

private final class RefreshStreamReader: @unchecked Sendable {
    private var iterator: AsyncStream<Int>.Iterator

    init(_ stream: AsyncStream<Int>) {
        self.iterator = stream.makeAsyncIterator()
    }

    func next() async -> Int? {
        await iterator.next()
    }
}

private struct K2AuthTimeoutError: Error {}

private func withK2AuthTimeout<T: Sendable>(
    _ seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw K2AuthTimeoutError()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw K2AuthTimeoutError() }
        return value
    }
}

@Suite("K2 AuthStore 修复（Critical 2：过期在途 refresh / 403 收紧 / compare-and-delete）", .serialized)
struct K2AuthFixTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func credential(
        refresh: String,
        access: String = "a-old",
        region: String? = "mainland"
    ) -> KimiCredential {
        KimiCredential(
            refreshToken: refresh,
            accessToken: access,
            expiresAt: now.addingTimeInterval(3600),
            tokenType: "Bearer",
            region: region
        )
    }

    private func makeStore(http: GatedAuthHTTP, credentials: K2AuthCredentialStore) -> KimiAuthStore {
        let defaults = UserDefaults(suiteName: "K2AuthFixTests.\(UUID().uuidString)")!
        return KimiAuthStore(
            http: http,
            credentials: credentials,
            deviceID: "k2-device",
            now: { [now] in now },
            region: .mainland,
            userDefaults: defaults
        )
    }

    @Test("① 旧 refresh 在途 → logout + 重新 pollOnce 写入 r_new → 旧 refresh 迟到 401 invalid_grant 不删 r_new")
    func staleRefresh401AfterLogoutAndReloginKeepsNewToken() async throws {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: "r_old"))
        let auth = makeStore(http: http, credentials: store)
        let reader = RefreshStreamReader(http.refreshStarted)

        let oldRefreshTask = Task { try await auth.bearerToken(forceRefresh: true) }
        let refreshID = try #require(try await withK2AuthTimeout(1) { await reader.next() })

        // 旧 refresh 在途时登出并重新设备登录写入 r_new
        try await auth.logout()
        http.setDeviceReply(
            deviceCode: "dc-relogin",
            body: #"{"access_token":"a_new","refresh_token":"r_new","expires_in":3600}"#
        )
        let result = try await auth.pollOnce(deviceCode: "dc-relogin")
        guard case let .authorized(polledCred) = result else {
            Issue.record("pollOnce 应返回 .authorized，实际 \(result)")
            return
        }
        #expect(polledCred.refreshToken == "r_new")
        #expect(polledCred.accessToken == "a_new")
        let clearAfterRelogin = store.clearCount

        http.releaseRefresh(
            id: refreshID,
            status: 401,
            body: #"{"error":"invalid_grant","error_description":"revoked"}"#
        )
        do {
            _ = try await withK2AuthTimeout(1) { try await oldRefreshTask.value }
            Issue.record("跨代际的旧 refresh 不应成功返回")
        } catch let error as KimiAuthError {
            #expect(error == .cancelled, "旧 refresh 应抛 .cancelled，实际得到 \(error)")
        }

        #expect(store.credential?.refreshToken == "r_new", "旧 refresh 的 401 绝不能删掉新登录写入的 r_new")
        #expect(store.credential?.accessToken == "a_new")
        #expect(store.clearCount == clearAfterRelogin, "旧 refresh 迟到不应额外触发 credentials.clear()")
    }

    @Test("② 旧 refresh 在途 → 直接新设备登录 pollOnce 写入 r_new → 旧 refresh 成功返回 r_old2 不覆盖 r_new 且调用方抛取消错")
    func staleRefreshSuccessAfterNewLoginDoesNotOverwrite() async throws {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: "r_old"))
        let auth = makeStore(http: http, credentials: store)
        let reader = RefreshStreamReader(http.refreshStarted)

        let oldRefreshTask = Task { try await auth.bearerToken(forceRefresh: true) }
        let refreshID = try #require(try await withK2AuthTimeout(1) { await reader.next() })

        http.setDeviceReply(
            deviceCode: "dc-new-login",
            body: #"{"access_token":"a_new","refresh_token":"r_new","expires_in":3600}"#
        )
        _ = try await auth.pollOnce(deviceCode: "dc-new-login")
        #expect(store.credential?.refreshToken == "r_new")

        http.releaseRefresh(
            id: refreshID,
            status: 200,
            body: #"{"access_token":"a_old2","refresh_token":"r_old2","expires_in":3600}"#
        )
        do {
            let token = try await withK2AuthTimeout(1) { try await oldRefreshTask.value }
            Issue.record("旧在途 refresh 不应覆盖新登录并返回 \(token)")
        } catch let error as KimiAuthError {
            #expect(error == .cancelled, "被新登录取代的旧 refresh 应抛 .cancelled，实际得到 \(error)")
        }

        #expect(store.credential?.refreshToken == "r_new", "旧 refresh 成功响应不得覆盖新登录的 r_new")
        #expect(store.credential?.accessToken == "a_new")
    }

    private func runOneRefresh(
        status: Int,
        body: String,
        initialToken: String = "keep-r1"
    ) async throws -> (error: (any Error)?, store: K2AuthCredentialStore) {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: initialToken))
        let auth = makeStore(http: http, credentials: store)
        let reader = RefreshStreamReader(http.refreshStarted)
        let task = Task { try await auth.bearerToken(forceRefresh: true) }
        let id = try #require(try await withK2AuthTimeout(1) { await reader.next() })
        http.releaseRefresh(id: id, status: status, body: body)
        do {
            _ = try await withK2AuthTimeout(1) { try await task.value }
            return (nil, store)
        } catch {
            return (error, store)
        }
    }

    @Test("③ 纯 HTTP 403 网关 HTML/非 OAuth 错误不清 Keychain；403 带 OAuth invalid_grant/invalid_client 仍判 revoked")
    func http403TightenedRevocationRules() async throws {
        // 纯 HTML 网关/WAF 403：抛 server/http 错误，不清凭证
        let html = try await runOneRefresh(
            status: 403,
            body: "<html><head><title>403 Forbidden</title></head><body>WAF blocked</body></html>"
        )
        #expect(html.store.credential?.refreshToken == "keep-r1", "纯 HTTP 403 HTML 不得清掉本地凭证")
        #expect(html.store.clearCount == 0)
        #expect((html.error as? KimiAuthError) != .unauthorized, "纯 403 HTML 不应抛 .unauthorized，实际 \(String(describing: html.error))")
        #expect(html.error is KimiAuthError)

        // 非 OAuth error 的 JSON 403 同样不清凭证
        let json403 = try await runOneRefresh(status: 403, body: #"{"message":"forbidden by gateway"}"#)
        #expect(json403.store.credential?.refreshToken == "keep-r1")
        #expect(json403.store.clearCount == 0)
        #expect((json403.error as? KimiAuthError) != .unauthorized)

        // 403 带明确 OAuth invalid_grant：判 revoked 清凭证
        let oauthGrant403 = try await runOneRefresh(
            status: 403,
            body: #"{"error":"invalid_grant","error_description":"revoked"}"#
        )
        #expect(oauthGrant403.store.credential == nil)
        #expect((oauthGrant403.error as? KimiAuthError) == .unauthorized)

        // 403 带明确 OAuth invalid_client：判 revoked 清凭证
        let oauthClient403 = try await runOneRefresh(
            status: 403,
            body: #"{"error":"invalid_client"}"#
        )
        #expect(oauthClient403.store.credential == nil)
        #expect((oauthClient403.error as? KimiAuthError) == .unauthorized)

        // 裸 HTTP 401（非 JSON body）仍按 OAuth 401 判 revoked 清对应旧 token
        let bare401 = try await runOneRefresh(status: 401, body: "Unauthorized")
        #expect(bare401.store.credential == nil)
        #expect((bare401.error as? KimiAuthError) == .unauthorized)
    }

    @Test("revoked compare-and-delete：Keychain 中 token 已被外部替换时即便旧 refresh 401/invalid_grant 也不删新 token")
    func revokedCompareAndDeleteProtectsExternallyReplacedToken() async throws {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: "r1"))
        let auth = makeStore(http: http, credentials: store)
        let reader = RefreshStreamReader(http.refreshStarted)

        let task = Task { try await auth.bearerToken(forceRefresh: true) }
        let id = try #require(try await withK2AuthTimeout(1) { await reader.next() })

        // 模拟外部（其他实例/进程）直接写入了新 token（未经本 actor 方法，generation 不变）
        try store.save(credential(refresh: "r_external", access: "a_external"))
        let clearsBefore = store.clearCount

        http.releaseRefresh(id: id, status: 401, body: #"{"error":"invalid_grant"}"#)
        do {
            _ = try await withK2AuthTimeout(1) { try await task.value }
            Issue.record("invalid_grant 应抛 unauthorized")
        } catch let error as KimiAuthError {
            #expect(error == .unauthorized)
        }

        #expect(store.credential?.refreshToken == "r_external", "compare-and-delete：当前 Keychain token 已非本次旧 token，绝不能删")
        #expect(store.clearCount == clearsBefore)
    }

    @Test("setRegion 使在途 refresh 失效：迟到 401 不清新区域/已清空凭证，抛 .cancelled")
    func setRegionInvalidatesInFlightRefresh() async throws {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: "m1", region: "mainland"))
        let auth = makeStore(http: http, credentials: store)
        let reader = RefreshStreamReader(http.refreshStarted)

        let task = Task { try await auth.bearerToken(forceRefresh: true) }
        let id = try #require(try await withK2AuthTimeout(1) { await reader.next() })

        try await auth.setRegion(.global)
        let clearsAfterSwitch = store.clearCount
        // 切换 region 后写入 global 凭证，确保旧 refresh 迟到 401 不会删它
        try store.save(credential(refresh: "g1", access: "ga1", region: "global"))

        http.releaseRefresh(id: id, status: 401, body: #"{"error":"invalid_grant"}"#)
        do {
            _ = try await withK2AuthTimeout(1) { try await task.value }
            Issue.record("setRegion 后旧 refresh 不应成功")
        } catch let error as KimiAuthError {
            #expect(error == .cancelled)
        }
        #expect(store.credential?.refreshToken == "g1")
        #expect(store.clearCount == clearsAfterSwitch)
    }

    @Test("④ refresh 响应省略 refresh_token 时保留旧 refresh_token")
    func refreshWithoutRefreshTokenKeepsOldOne() async throws {
        let http = GatedAuthHTTP()
        let store = K2AuthCredentialStore(credential(refresh: "keep-refresh"))
        let auth = makeStore(http: http, credentials: store)

        // 起一个后台任务收到 refresh 请求后立即放行响应
        let reader = RefreshStreamReader(http.refreshStarted)
        let releaseTask = Task {
            if let id = await reader.next() {
                http.releaseRefresh(
                    id: id,
                    status: 200,
                    body: #"{"access_token":"a-new","expires_in":3600,"token_type":"Bearer"}"#
                )
            }
        }
        let token = try await withK2AuthTimeout(1) { try await auth.bearerToken(forceRefresh: true) }
        _ = await releaseTask.value

        #expect(token == "keep-refresh")
        #expect(store.credential?.refreshToken == "keep-refresh")
        #expect(store.credential?.accessToken == "a-new")
    }
}
