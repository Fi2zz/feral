import AuthenticationServices
import SwiftUI
import UIKit

@MainActor
@Observable
final class KimiLoginCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Phase: Equatable {
        case idle
        case authorizing
        case waiting
        case loggedIn
        case failed(String)
    }

    private let auth: KimiAuthStore
    private(set) var phase: Phase = .idle
    private var session: ASWebAuthenticationSession?
    private var pollTask: Task<Void, Never>?

    init(auth: KimiAuthStore = .shared) {
        self.auth = auth
        super.init()
    }

    func start() async {
        guard phase != .authorizing, phase != .waiting else { return }
        phase = .authorizing
        do {
            let authorization = try await auth.beginAuthorization()
            let session = ASWebAuthenticationSession(
                url: authorization.verificationURL,
                callbackURLScheme: "kimicode"
            ) { [weak self] _, error in
                guard let self, self.phase == .waiting else { return }
                if let error,
                   (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    self.cancel()
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            guard session.start() else {
                fail("无法打开登录页，请重试。")
                return
            }
            self.session = session
            phase = .waiting
            pollTask = Task { [weak self] in
                await self?.poll(authorization)
            }
        } catch {
            phase = .failed(Self.message(error))
        }
    }

    func cancel() {
        pollTask?.cancel()
        session?.cancel()
        pollTask = nil
        session = nil
        phase = .idle
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }

    private func poll(_ authorization: KimiDeviceAuthorization) async {
        var interval = max(1, authorization.interval)
        while !Task.isCancelled, Date() < authorization.expiresAt {
            do {
                switch try await auth.pollOnce(deviceCode: authorization.deviceCode) {
                case .authorized:
                    session?.cancel()
                    session = nil
                    phase = .loggedIn
                    return
                case .pending:
                    break
                case .slowDown:
                    interval += 5
                case .denied:
                    fail("登录被拒绝。")
                    return
                case .expired:
                    fail("授权已过期，请重新登录。")
                    return
                }
            } catch {
                fail(Self.message(error))
                return
            }
            try? await Task.sleep(for: .seconds(interval))
        }
        if phase == .waiting { fail("登录超时，请重试。") }
    }

    private func fail(_ message: String) {
        session?.cancel()
        session = nil
        phase = .failed(message)
    }

    private static func message(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

struct KimiLoginView: View {
    var onChanged: () -> Void = {}

    @State private var coordinator = KimiLoginCoordinator()
    @State private var loggedIn = false
    @State private var deviceCount: Int?
    @State private var confirmingSignOut = false

    private var isWaiting: Bool {
        coordinator.phase == .authorizing || coordinator.phase == .waiting
    }

    var body: some View {
        Group {
            if loggedIn {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已登录 Kimi")
                            if let deviceCount {
                                Text(deviceCount == 0 ? "账号下还没有电脑" : "账号下 \(deviceCount) 台电脑")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                    }
                    .foregroundStyle(.green)
                    Spacer(minLength: 8)
                    Button("退出登录", role: .destructive) {
                        confirmingSignOut = true
                    }
                }
            } else {
                if isWaiting {
                    waiting
                } else {
                    Button("登录 Kimi") {
                        _Concurrency.Task { await coordinator.start() }
                    }
                }
                if case let .failed(message) = coordinator.phase {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .task {
            loggedIn = await KimiAuthStore.shared.isLoggedIn
            if loggedIn { await refreshDeviceCount() }
        }
        .onChange(of: coordinator.phase) { _, phase in
            if phase == .loggedIn {
                loggedIn = true
                onChanged()
                _Concurrency.Task { await refreshDeviceCount() }
            }
        }
        .onDisappear {
            coordinator.cancel()
        }
        .confirmationDialog(
            "退出 Kimi 登录？",
            isPresented: $confirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("退出登录", role: .destructive, action: signOut)
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新登录，本机已配对的 Kimi 电脑也会被移除。")
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 8) {
            if coordinator.phase == .waiting {
                Text("在浏览器里完成 Kimi 登录，然后回到这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                ProgressView()
                Text(coordinator.phase == .authorizing ? "正在准备授权…" : "等待确认…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func signOut() {
        coordinator.cancel()
        _Concurrency.Task {
            try? await KimiAuthStore.shared.logout()
            KimiDeviceIdentity.reset()
            let store = RemoteServerStore()
            if let servers = try? store.load() {
                for server in servers where server.provider == .kimiCode {
                    _ = try? store.remove(id: server.id)
                }
            }
            loggedIn = false
            deviceCount = nil
            onChanged()
        }
    }

    private func refreshDeviceCount() async {
        guard await KimiAuthStore.shared.isLoggedIn else {
            deviceCount = nil
            return
        }
        deviceCount = (try? await KimiDeviceClient().devices().devices.count)
    }
}
