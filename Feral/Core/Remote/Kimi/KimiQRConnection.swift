import Foundation
import Observation

/// 管理一次扫码连接的生命周期：登出或取消后让在途结果作废，避免保存或回调。
@MainActor
@Observable
final class KimiQRConnection {
    private(set) var isConnecting = false
    private(set) var error: String?

    private var generation = 0
    private var task: Task<Void, Never>?

    func connect(
        deviceID: String,
        isStillLoggedIn: @escaping @MainActor () async -> Bool,
        resolve: @escaping @MainActor (String) async throws -> KimiDevice,
        save: @escaping @MainActor (KimiDevice) throws -> RemoteServer,
        storeFailed: @escaping @MainActor () -> Bool,
        onPaired: @escaping @MainActor (RemoteServer) -> Void
    ) {
        guard !isConnecting else { return }
        isConnecting = true
        error = nil
        generation &+= 1
        let attempt = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let device = try await resolve(deviceID)
                guard self.isCurrent(attempt) else { return }
                guard await self.stillLoggedIn(isStillLoggedIn, attempt: attempt) else { return }
                do {
                    let server = try save(device)
                    guard self.isCurrent(attempt) else { return }
                    self.finish(attempt: attempt)
                    onPaired(server)
                } catch {
                    guard self.isCurrent(attempt) else { return }
                    self.finish(attempt: attempt)
                    self.error = "保存到钥匙串失败：\(error.localizedDescription)"
                }
            } catch {
                guard self.isCurrent(attempt) else { return }
                guard await self.stillLoggedIn(isStillLoggedIn, attempt: attempt) else { return }
                guard self.isCurrent(attempt) else { return }
                self.finish(attempt: attempt)
                if !storeFailed() {
                    self.error = (error as? RemoteError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        isConnecting = false
        error = nil
    }

    func clearError() {
        error = nil
    }

    private func stillLoggedIn(
        _ check: @escaping @MainActor () async -> Bool,
        attempt: Int
    ) async -> Bool {
        let loggedIn = await check()
        guard isCurrent(attempt) else { return false }
        guard loggedIn else {
            finish(attempt: attempt)
            return false
        }
        return true
    }

    private func isCurrent(_ attempt: Int) -> Bool {
        !Task.isCancelled && attempt == generation
    }

    private func finish(attempt: Int) {
        guard attempt == generation else { return }
        isConnecting = false
        task = nil
    }
}
