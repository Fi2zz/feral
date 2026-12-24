import SafariServices
import SwiftUI

/// OpenCode 账号登录区。登录走 Console 的设备码流程：
/// 内置浏览器确认一段短代码，App 在后台轮询，成功后浏览器自动收起。
struct OpenCodeAuthSection: View {
    let onSignedIn: () -> Void
    let onSignedOut: () -> Void

    @State private var coordinator: OpenCodeLoginCoordinator
    @State private var confirmingSignOut = false

    @MainActor
    init(
        onSignedIn: @escaping () -> Void,
        onSignedOut: @escaping () -> Void,
        coordinator: OpenCodeLoginCoordinator? = nil
    ) {
        self.onSignedIn = onSignedIn
        self.onSignedOut = onSignedOut
        _coordinator = State(initialValue: coordinator ?? OpenCodeLoginCoordinator())
    }

    var body: some View {
        @Bindable var coordinator = coordinator
        Section {
            // 稳定容器：按钮/等待态切换不能触发 onDisappear，否则会立刻取消登录。
            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .onDisappear {
                coordinator.cancel()
            }
        }
        .sheet(item: $coordinator.browser) { page in
            OpenCodeBrowserSheet(url: page.url) {
                coordinator.browserClosed()
            }
            .ignoresSafeArea()
        }
        .onChange(of: coordinator.phase) { _, phase in
            if phase == .signedIn {
                onSignedIn()
            }
        }
        .confirmationDialog(
            "退出 OpenCode 登录？",
            isPresented: $confirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("退出登录", role: .destructive, action: signOut)
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新登录才能继续使用 OpenCode。")
        }
    }

    @ViewBuilder
    private var content: some View {
        if coordinator.isSignedIn {
            HStack {
                Label("已登录 OpenCode", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer(minLength: 8)
                Button("退出登录", role: .destructive) {
                    confirmingSignOut = true
                }
            }
        } else {
            switch coordinator.phase {
            case .starting:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在准备登录…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .waiting(let device):
                waiting(device)
            case .failed(let message):
                loginButton
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            case .idle, .signedIn:
                loginButton
            }
        }
    }

    private var loginButton: some View {
        Button("登录 OpenCode") {
            coordinator.start()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func waiting(_ device: OpenCodeAuth.DeviceCode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("在浏览器里确认这段代码：")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(device.userCode)
                .font(.title3.monospaced())
                .textSelection(.enabled)
            Button("打开浏览器") {
                coordinator.openBrowser()
            }
            HStack(spacing: 8) {
                ProgressView()
                Text("等待确认…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func signOut() {
        coordinator.signOut()
        onSignedOut()
    }
}

/// 用内置 Safari 视图完成设备码确认，避免跳去外部 Safari 后回不来。
private struct OpenCodeBrowserSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onFinish()
        }
    }
}
