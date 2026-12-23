import AuthenticationServices
import KimiKit
import SwiftUI
import UIKit

protocol KimiAuthSession: AnyObject {
    var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? { get set }
    var prefersEphemeralWebBrowserSession: Bool { get set }
    func start() -> Bool
    func cancel()
}

extension ASWebAuthenticationSession: KimiAuthSession {}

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
    private let makeSession: @MainActor (URL, String, @escaping ASWebAuthenticationSession.CompletionHandler) -> any KimiAuthSession
    private(set) var phase: Phase = .idle
    private var session: (any KimiAuthSession)?
    private var pollTask: Task<Void, Never>?
    private var attempt = 0

    init(
        auth: KimiAuthStore = .shared,
        makeSession: @escaping @MainActor (
            URL,
            String,
            @escaping ASWebAuthenticationSession.CompletionHandler
        ) -> any KimiAuthSession = { url, scheme, completion in
            ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: scheme,
                completionHandler: completion
            )
        }
    ) {
        self.auth = auth
        self.makeSession = makeSession
        super.init()
    }

    func start() async {
        guard phase != .authorizing, phase != .waiting else { return }
        attempt &+= 1
        let currentAttempt = attempt
        phase = .authorizing
        do {
            let authorization = try await auth.beginAuthorization()
            guard currentAttempt == attempt else { return }
            let session = makeSession(
                authorization.verificationURL,
                "kimicode"
            ) { [weak self] _, error in
                guard let self,
                      self.phase == .waiting,
                      currentAttempt == self.attempt
                else { return }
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
            guard currentAttempt == attempt else { return }
            phase = .failed(Self.message(error))
        }
    }

    func cancel() {
        attempt &+= 1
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
                let result = try await auth.pollOnce(deviceCode: authorization.deviceCode)
                guard !Task.isCancelled else { return }
                switch result {
                case .authorized:
                    phase = .loggedIn
                    session?.cancel()
                    session = nil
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
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                fail(Self.message(error))
                return
            }
            try? await Task.sleep(for: .seconds(interval))
        }
        guard !Task.isCancelled else { return }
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
    var regionToken: Int = 0

    @State private var coordinator: KimiLoginCoordinator
    @State private var loggedIn = false
    @State private var deviceCount: Int?
    @State private var confirmingSignOut = false
    @State private var region: KimiRegion = .mainland

    @MainActor
    init(
        onChanged: @escaping () -> Void = {},
        coordinator: KimiLoginCoordinator? = nil,
        regionToken: Int = 0
    ) {
        self.onChanged = onChanged
        self.regionToken = regionToken
        _coordinator = State(initialValue: coordinator ?? KimiLoginCoordinator())
    }

    private var isWaiting: Bool {
        coordinator.phase == .authorizing || coordinator.phase == .waiting
    }

    var body: some View {
        // 稳定容器：按钮/等待态切换不能触发 onDisappear，否则会立刻取消登录会话。
        VStack(alignment: .leading, spacing: 8) {
            if loggedIn {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已登录 Kimi")
                            Text("当前区服：\(KimiRegionSupport.displayName(region)) · 切换账号请先退出登录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                if !isWaiting {
                    Picker("登录区域", selection: $region) {
                        Text("中国大陆").tag(KimiRegion.mainland)
                        Text("Global（国际区）").tag(KimiRegion.global)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: region) { _, newRegion in
                        applyRegion(newRegion)
                    }
                    .accessibilityIdentifier("kimi.login.region")
                }
                if isWaiting {
                    waiting
                } else {
                    Button("登录 Kimi") {
                        _Concurrency.Task { await coordinator.start() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                if case let .failed(message) = coordinator.phase {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .task(id: regionToken) {
            await refreshAuthState()
        }
        .onChange(of: coordinator.phase) { _, phase in
            if phase == .loggedIn {
                loggedIn = true
                onChanged()
                _Concurrency.Task {
                    await refreshAuthState()
                }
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
                for server in servers where server.requiresKimiAccount {
                    _ = try? store.remove(id: server.id)
                }
            }
            loggedIn = false
            deviceCount = nil
            onChanged()
        }
    }

    private func refreshAuthState() async {
        let logged = await KimiAuthStore.shared.isLoggedIn
        let currentRegion = await KimiAuthStore.shared.currentRegion()
        loggedIn = logged
        region = currentRegion
        if logged {
            await refreshDeviceCount()
        } else {
            deviceCount = nil
        }
    }

    private func applyRegion(_ newRegion: KimiRegion) {
        _Concurrency.Task {
            do {
                try await KimiAuthStore.shared.setRegion(newRegion)
            } catch {
                return
            }
            let wasLoggedIn = await MainActor.run { loggedIn }
            let nowLoggedIn = await KimiAuthStore.shared.isLoggedIn
            await MainActor.run {
                loggedIn = nowLoggedIn
                if !nowLoggedIn {
                    deviceCount = nil
                }
                if wasLoggedIn {
                    onChanged()
                }
            }
            if nowLoggedIn {
                await refreshDeviceCount()
            }
        }
    }

    private func refreshDeviceCount() async {
        guard await KimiAuthStore.shared.isLoggedIn else {
            deviceCount = nil
            return
        }
        let origin = await KimiAuthStore.shared.currentRegion().relayOrigin
        deviceCount = (try? await KimiDeviceClient(relayOrigin: URL(string: origin)).devices().devices.count)
    }
}
