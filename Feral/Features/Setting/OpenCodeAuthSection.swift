import SwiftUI

/// OpenCode 账号登录区。登录走 Console 的设备码流程：
/// 打开浏览器确认一段短代码，App 在后台轮询，成功后 token 自动进钥匙串。
struct OpenCodeAuthSection: View {
    let onSignedIn: () -> Void
    let onSignedOut: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var signedIn = OpenCodeAuth.shared.isSignedIn()
    @State private var device: OpenCodeAuth.DeviceCode?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var confirmingSignOut = false

    var body: some View {
        Section {
            if signedIn {
                HStack {
                    Label("已登录 OpenCode", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer(minLength: 8)
                    Button("退出登录", role: .destructive) {
                        confirmingSignOut = true
                    }
                }
            } else if let device {
                waiting(device)
            } else {
                Button("登录 OpenCode", action: login)
            }
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onDisappear {
            task?.cancel()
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

    private func waiting(_ device: OpenCodeAuth.DeviceCode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("在浏览器里确认这段代码：")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(device.userCode)
                .font(.title3.monospaced())
                .textSelection(.enabled)
            Button("打开浏览器") {
                openURL(device.verificationURL)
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

    private func login() {
        failure = nil
        task?.cancel()
        task = Task {
            do {
                let device = try await OpenCodeAuth.shared.startSignIn()
                try Task.checkCancellation()
                self.device = device
                openURL(device.verificationURL)
                _ = try await OpenCodeAuth.shared.waitForApproval(device)
                try Task.checkCancellation()
                self.device = nil
                signedIn = true
                onSignedIn()
            } catch is CancellationError {
                self.device = nil
            } catch {
                self.device = nil
                failure = error.localizedDescription
            }
        }
    }

    private func signOut() {
        task?.cancel()
        OpenCodeAuth.shared.signOut()
        signedIn = false
        device = nil
        failure = nil
        onSignedOut()
    }
}
