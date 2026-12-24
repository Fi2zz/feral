import Foundation
import Observation

@MainActor
protocol OpenCodeAuthenticating {
    func isSignedIn() -> Bool
    func startSignIn() async throws -> OpenCodeAuth.DeviceCode
    func waitForApproval(_ device: OpenCodeAuth.DeviceCode) async throws -> OpenCodeAuth.Credential
    func signOut()
}

/// OpenCode 设备码登录的状态机。登录轮询挂在协调器上而不是视图条件分支里，
/// 这样等待态/按钮态切换不会取消任务；浏览器由视图绑定 `browser` 呈现。
@MainActor
@Observable
final class OpenCodeLoginCoordinator {
    enum Phase: Equatable {
        case idle
        case starting
        case waiting(OpenCodeAuth.DeviceCode)
        case signedIn
        case failed(String)
    }

    struct BrowserPage: Identifiable, Equatable {
        let id = UUID()
        let url: URL
    }

    private let auth: any OpenCodeAuthenticating
    private(set) var phase: Phase = .idle
    private(set) var isSignedIn: Bool
    var browser: BrowserPage?
    private var task: Task<Void, Never>?
    private var attempt = 0

    init(auth: (any OpenCodeAuthenticating)? = nil) {
        let auth = auth ?? OpenCodeAuth.shared
        self.auth = auth
        isSignedIn = auth.isSignedIn()
    }

    func start() {
        switch phase {
        case .starting, .waiting, .signedIn:
            return
        case .idle, .failed:
            break
        }

        attempt &+= 1
        let current = attempt
        task?.cancel()
        browser = nil
        phase = .starting
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if current == attempt { task = nil }
            }
            do {
                let device = try await auth.startSignIn()
                guard !Task.isCancelled, current == attempt else { return }
                phase = .waiting(device)
                browser = BrowserPage(url: device.verificationURL)
                _ = try await auth.waitForApproval(device)
                guard !Task.isCancelled, current == attempt else { return }
                browser = nil
                isSignedIn = true
                phase = .signedIn
            } catch is CancellationError {
                guard current == attempt else { return }
                browser = nil
                phase = .idle
            } catch {
                guard current == attempt else { return }
                browser = nil
                phase = .failed(Self.message(error))
            }
        }
    }

    /// 等待态点「打开浏览器」或在用户手动收起浏览器后重新打开确认页。
    func openBrowser() {
        guard case .waiting(let device) = phase else { return }
        browser = BrowserPage(url: device.verificationURL)
    }

    /// 用户关闭内置浏览器后继续保留验证码与轮询。
    func browserClosed() {
        browser = nil
    }

    /// 离开设置页或退出登录时中止当前登录尝试。
    func cancel() {
        attempt &+= 1
        task?.cancel()
        task = nil
        browser = nil
        phase = .idle
    }

    func signOut() {
        cancel()
        auth.signOut()
        isSignedIn = false
    }

    private static func message(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
