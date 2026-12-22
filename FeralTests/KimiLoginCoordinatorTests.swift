import AuthenticationServices
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Feral

private final class InMemoryKimiCredentialStore: KimiCredentialStore, @unchecked Sendable {
    private var credential: KimiCredential?

    func load() throws -> KimiCredential? { credential }
    func save(_ credential: KimiCredential) throws { self.credential = credential }
    func clear() throws { credential = nil }
}

private actor AuthHTTPGate {
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func markEntered() {
        entered = true
        for waiter in enteredWaiters { waiter.resume() }
        enteredWaiters.removeAll()
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func openGate() {
        open = true
        for waiter in openWaiters { waiter.resume() }
        openWaiters.removeAll()
    }

    func waitUntilOpen() async {
        guard !open else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }
}

private final class FakeKimiLoginHTTP: KimiAuthHTTP, @unchecked Sendable {
    private let authorizationGate: AuthHTTPGate?
    private let tokenGate: AuthHTTPGate?
    private let waitForCancellationOnToken: Bool

    init(
        authorizationGate: AuthHTTPGate? = nil,
        tokenGate: AuthHTTPGate? = nil,
        waitForCancellationOnToken: Bool = false
    ) {
        self.authorizationGate = authorizationGate
        self.tokenGate = tokenGate
        self.waitForCancellationOnToken = waitForCancellationOnToken
    }

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        if path == "/api/oauth/device_authorization" {
            if let authorizationGate {
                await authorizationGate.markEntered()
                await authorizationGate.waitUntilOpen()
            }
            return Data(#"""
            {"device_code":"dc","user_code":"uc","verification_uri":"https://auth.kimi.com/device","verification_uri_complete":"https://auth.kimi.com/device?code=uc","expires_in":1800,"interval":5}
            """#.utf8)
        }
        if path == "/api/oauth/token" {
            if let tokenGate {
                await tokenGate.markEntered()
            }
            if waitForCancellationOnToken {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    throw URLError(.cancelled)
                }
            }
            return Data(#"{"error":"authorization_pending"}"#.utf8)
        }
        return Data()
    }
}

private final class FakeAuthSession: KimiAuthSession {
    var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)?
    var prefersEphemeralWebBrowserSession = false
    private(set) var started = false
    private(set) var cancelled = false

    func start() -> Bool {
        started = true
        return true
    }

    func cancel() {
        cancelled = true
    }
}

@MainActor
private func makeAuth(
    http: FakeKimiLoginHTTP,
    now: @escaping @Sendable () -> Date = Date.init
) -> KimiAuthStore {
    KimiAuthStore(
        http: http,
        credentials: InMemoryKimiCredentialStore(),
        deviceID: "device-1",
        now: now
    )
}

@MainActor
private final class ViewProbe {
    var appeared = false
    var disappeared = false
}

@MainActor
private func settle() async {
    for _ in 0..<4 {
        try? await Task.sleep(for: .milliseconds(25))
    }
}

@Suite("Kimi 登录协调器", .serialized)
struct KimiLoginCoordinatorTests {
    @MainActor
    @Test("授权请求返回前取消后不再打开会话")
    func cancelWhileAuthorizingDoesNotStartSession() async {
        let gate = AuthHTTPGate()
        let http = FakeKimiLoginHTTP(authorizationGate: gate)
        let auth = makeAuth(http: http)
        var sessions: [FakeAuthSession] = []
        let coordinator = KimiLoginCoordinator(auth: auth) { _, _, _ in
            let session = FakeAuthSession()
            sessions.append(session)
            return session
        }

        let start = Task { await coordinator.start() }
        await gate.waitUntilEntered()
        #expect(coordinator.phase == .authorizing)

        coordinator.cancel()
        await gate.openGate()
        await start.value

        #expect(coordinator.phase == .idle)
        #expect(sessions.isEmpty)
    }

    @MainActor
    @Test("取消轮询后不显示已取消错误")
    func cancelWhilePollingDoesNotFail() async {
        let tokenGate = AuthHTTPGate()
        let http = FakeKimiLoginHTTP(
            tokenGate: tokenGate,
            waitForCancellationOnToken: true
        )
        let auth = makeAuth(http: http)
        let session = FakeAuthSession()
        let coordinator = KimiLoginCoordinator(auth: auth) { _, _, _ in session }

        let start = Task { await coordinator.start() }
        await start.value
        await tokenGate.waitUntilEntered()
        #expect(coordinator.phase == .waiting)

        coordinator.cancel()
        await settle()

        #expect(coordinator.phase == .idle)
    }

    @MainActor
    @Test("登录阶段切换不会触发视图消失取消")
    func phaseSwitchDoesNotCancelLogin() async {
        let http = FakeKimiLoginHTTP()
        let auth = makeAuth(http: http)
        let session = FakeAuthSession()
        let coordinator = KimiLoginCoordinator(auth: auth) { _, _, _ in session }
        let probe = ViewProbe()
        let view = NavigationStack {
            Form {
                Section("Kimi Code") {
                    KimiLoginView(coordinator: coordinator)
                }
            }
            .onAppear { probe.appeared = true }
            .onDisappear { probe.disappeared = true }
        }

        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let controller = UIHostingController(rootView: view)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        await settle()

        #expect(probe.appeared)
        await coordinator.start()
        await settle()

        #expect(coordinator.phase == .waiting)
        #expect(session.started)
        #expect(!session.cancelled)

        window.rootViewController = nil
        controller.view.removeFromSuperview()
        window.isHidden = true
        await settle()

        #expect(probe.disappeared)
        #expect(coordinator.phase == .idle)
        #expect(session.cancelled)
    }
}
