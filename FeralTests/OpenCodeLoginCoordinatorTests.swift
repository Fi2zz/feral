import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Feral

@MainActor
private final class FakeOpenCodeAuth: OpenCodeAuthenticating {
    var signedIn = false
    var startResult: Result<OpenCodeAuth.DeviceCode, Error>?
    private var approvalContinuation: CheckedContinuation<OpenCodeAuth.Credential, Error>?
    private(set) var startCalls = 0
    private(set) var pollCalls = 0
    private(set) var pollCancelled = false
    private(set) var signOutCalls = 0

    func isSignedIn() -> Bool { signedIn }

    func startSignIn() async throws -> OpenCodeAuth.DeviceCode {
        startCalls += 1
        guard let startResult else { throw OpenCodeAuth.Failure.invalidResponse }
        return try startResult.get()
    }

    func waitForApproval(_ device: OpenCodeAuth.DeviceCode) async throws -> OpenCodeAuth.Credential {
        pollCalls += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    pollCancelled = true
                    continuation.resume(throwing: CancellationError())
                } else {
                    approvalContinuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelApproval()
            }
        }
    }

    func signOut() {
        signOutCalls += 1
        signedIn = false
    }

    func approve() {
        finishApproval(.success(OpenCodeAuth.Credential(
            access: "access-token",
            refresh: "refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        )))
    }

    func reject(_ error: Error) {
        finishApproval(.failure(error))
    }

    private func cancelApproval() {
        pollCancelled = true
        finishApproval(.failure(CancellationError()))
    }

    private func finishApproval(_ result: Result<OpenCodeAuth.Credential, Error>) {
        guard let approvalContinuation else { return }
        self.approvalContinuation = nil
        approvalContinuation.resume(with: result)
    }
}

@MainActor
private final class ViewProbe {
    var appeared = false
    var disappeared = false
    var signedInCalls = 0
    var signedOutCalls = 0
}

private func makeDevice() -> OpenCodeAuth.DeviceCode {
    OpenCodeAuth.DeviceCode(
        deviceCode: "device-1",
        userCode: "ABCD-EFGH",
        verificationURL: URL(string: "https://opencode.ai/console/device?user_code=ABCD-EFGH&client_id=feral")!,
        expiresAt: Date().addingTimeInterval(600),
        interval: 5
    )
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () -> Bool
) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private func settle() async {
    for _ in 0..<4 {
        try? await Task.sleep(for: .milliseconds(25))
    }
}

@MainActor
private func host<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
    let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first
    let window = scene.map { UIWindow(windowScene: $0) }
        ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let controller = UIHostingController(rootView: view)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.layoutIfNeeded()
    return (window, controller)
}

@MainActor
private func unhost<V: View>(_ window: UIWindow, _ controller: UIHostingController<V>) {
    window.rootViewController = nil
    controller.view.removeFromSuperview()
    window.isHidden = true
}

@Suite("OpenCode 登录协调器", .serialized)
struct OpenCodeLoginCoordinatorTests {
    @MainActor
    @Test("等待批准时保留验证码，关闭浏览器继续轮询，批准后自动收尾")
    func keepsWaitingUntilApproved() async {
        let fake = FakeOpenCodeAuth()
        let code = makeDevice()
        fake.startResult = .success(code)
        let coordinator = OpenCodeLoginCoordinator(auth: fake)

        coordinator.start()
        await waitUntil { coordinator.phase == .waiting(code) }
        await waitUntil { fake.pollCalls == 1 }

        #expect(coordinator.phase == .waiting(code))
        #expect(coordinator.browser?.url == code.verificationURL)
        #expect(!fake.pollCancelled)
        #expect(!coordinator.isSignedIn)

        coordinator.browserClosed()
        await settle()
        #expect(coordinator.phase == .waiting(code))
        #expect(coordinator.browser == nil)
        #expect(!fake.pollCancelled)

        coordinator.openBrowser()
        #expect(coordinator.browser?.url == code.verificationURL)

        fake.approve()
        await waitUntil { coordinator.phase == .signedIn }
        #expect(coordinator.isSignedIn)
        #expect(coordinator.browser == nil)
        #expect(fake.pollCalls == 1)
    }

    @MainActor
    @Test("浏览器里拒绝时显示可读错误并收起浏览器")
    func denialShowsFailure() async {
        let fake = FakeOpenCodeAuth()
        fake.startResult = .success(makeDevice())
        let coordinator = OpenCodeLoginCoordinator(auth: fake)

        coordinator.start()
        await waitUntil { fake.pollCalls == 1 }
        fake.reject(OpenCodeAuth.Failure.denied)

        await waitUntil {
            if case .failed = coordinator.phase { true } else { false }
        }
        #expect(coordinator.phase == .failed(OpenCodeAuth.Failure.denied.localizedDescription))
        #expect(coordinator.browser == nil)
        #expect(!coordinator.isSignedIn)
    }

    @MainActor
    @Test("取消后忽略迟到的批准结果")
    func cancelIgnoresLateApproval() async {
        let fake = FakeOpenCodeAuth()
        let code = makeDevice()
        fake.startResult = .success(code)
        let coordinator = OpenCodeLoginCoordinator(auth: fake)

        coordinator.start()
        await waitUntil { coordinator.phase == .waiting(code) }
        await waitUntil { fake.pollCalls == 1 }

        coordinator.cancel()
        await settle()
        #expect(coordinator.phase == .idle)
        #expect(coordinator.browser == nil)
        #expect(fake.pollCancelled)

        fake.approve()
        await settle()
        #expect(coordinator.phase == .idle)
        #expect(!coordinator.isSignedIn)
    }

    @MainActor
    @Test("发起登录失败时显示错误并允许重试")
    func startFailureShowsErrorAndAllowsRetry() async {
        let fake = FakeOpenCodeAuth()
        fake.startResult = .failure(OpenCodeAuth.Failure.invalidResponse)
        let coordinator = OpenCodeLoginCoordinator(auth: fake)

        coordinator.start()
        await waitUntil {
            if case .failed = coordinator.phase { true } else { false }
        }
        #expect(coordinator.phase == .failed(OpenCodeAuth.Failure.invalidResponse.localizedDescription))
        #expect(coordinator.browser == nil)

        let code = makeDevice()
        fake.startResult = .success(code)
        coordinator.start()
        await waitUntil { coordinator.phase == .waiting(code) }
        #expect(fake.startCalls == 2)
    }

    @MainActor
    @Test("退出登录会取消进行中的轮询并清空登录态")
    func signOutCancelsAndClearsState() async {
        let fake = FakeOpenCodeAuth()
        fake.signedIn = true
        fake.startResult = .success(makeDevice())
        let coordinator = OpenCodeLoginCoordinator(auth: fake)

        #expect(coordinator.isSignedIn)
        coordinator.start()
        await waitUntil { fake.pollCalls == 1 }

        coordinator.signOut()
        await settle()
        #expect(!coordinator.isSignedIn)
        #expect(coordinator.phase == .idle)
        #expect(coordinator.browser == nil)
        #expect(fake.signOutCalls == 1)
    }

    @MainActor
    @Test("登录阶段切换不触发视图消失取消")
    func phaseSwitchDoesNotCancelLogin() async {
        let fake = FakeOpenCodeAuth()
        let code = makeDevice()
        fake.startResult = .success(code)
        let coordinator = OpenCodeLoginCoordinator(auth: fake)
        let probe = ViewProbe()
        let view = NavigationStack {
            Form {
                OpenCodeAuthSection(
                    onSignedIn: { probe.signedInCalls += 1 },
                    onSignedOut: { probe.signedOutCalls += 1 },
                    coordinator: coordinator
                )
            }
            .onAppear { probe.appeared = true }
            .onDisappear { probe.disappeared = true }
        }

        let (window, controller) = host(view)
        await settle()
        #expect(probe.appeared)

        coordinator.start()
        await waitUntil { coordinator.phase == .waiting(code) }
        await waitUntil { fake.pollCalls == 1 }
        await settle()

        #expect(coordinator.phase == .waiting(code))
        #expect(!fake.pollCancelled)
        #expect(coordinator.browser?.url == code.verificationURL)

        fake.approve()
        await waitUntil { coordinator.phase == .signedIn }
        await waitUntil { probe.signedInCalls == 1 }
        #expect(probe.signedInCalls == 1)
        #expect(coordinator.browser == nil)

        unhost(window, controller)
        await settle()
        #expect(probe.disappeared)
    }
}
