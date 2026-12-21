import Foundation
import Testing

@testable import Feral

private actor KimiDeviceGate {
    private var continuation: CheckedContinuation<KimiDevice, any Error>?
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []

    func resolve(_ deviceID: String) async throws -> KimiDevice {
        entered = true
        for waiter in enteredWaiters { waiter.resume() }
        enteredWaiters.removeAll()
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func succeed(_ device: KimiDevice) {
        continuation?.resume(returning: device)
        continuation = nil
    }
}

@MainActor
private func settleConnection() async {
    for _ in 0..<5 {
        try? await Task.sleep(for: .milliseconds(20))
    }
}

@Suite("Kimi 扫码连接", .serialized)
@MainActor
struct KimiQRConnectionTests {
    private func device() -> KimiDevice {
        KimiDevice(deviceID: "dev-1", alias: "Mac", status: "online")
    }

    @Test("连接中登出后不再保存或回调")
    func logoutDuringConnectSkipsSaveAndPair() async {
        let gate = KimiDeviceGate()
        let connection = KimiQRConnection()
        var loggedIn = true
        var saveCalls = 0
        var paired: RemoteServer?

        connection.connect(
            deviceID: "dev-1",
            isStillLoggedIn: { loggedIn },
            resolve: { _ in try await gate.resolve("dev-1") },
            save: { device in
                saveCalls += 1
                return device.server()
            },
            storeFailed: { false },
            onPaired: { paired = $0 }
        )

        #expect(connection.isConnecting)
        await gate.waitUntilEntered()
        loggedIn = false
        await gate.succeed(device())
        await settleConnection()

        #expect(saveCalls == 0)
        #expect(paired == nil)
        #expect(!connection.isConnecting)
        #expect(connection.error == nil)
    }

    @Test("取消连接后丢弃在途结果")
    func cancelDuringConnectDropsResult() async {
        let gate = KimiDeviceGate()
        let connection = KimiQRConnection()
        var saveCalls = 0
        var paired: RemoteServer?

        connection.connect(
            deviceID: "dev-1",
            isStillLoggedIn: { true },
            resolve: { _ in try await gate.resolve("dev-1") },
            save: { device in
                saveCalls += 1
                return device.server()
            },
            storeFailed: { false },
            onPaired: { paired = $0 }
        )
        await gate.waitUntilEntered()
        connection.cancel()
        await gate.succeed(device())
        await settleConnection()

        #expect(saveCalls == 0)
        #expect(paired == nil)
        #expect(!connection.isConnecting)
    }

    @Test("连接成功保存并回调一次")
    func connectsSavesAndPairs() async {
        let connection = KimiQRConnection()
        var saveCalls = 0
        var paired: RemoteServer?

        connection.connect(
            deviceID: "dev-1",
            isStillLoggedIn: { true },
            resolve: { _ in self.device() },
            save: { device in
                saveCalls += 1
                return device.server()
            },
            storeFailed: { false },
            onPaired: { paired = $0 }
        )
        await settleConnection()

        #expect(saveCalls == 1)
        #expect(paired?.id == "kimi-dev-1")
        #expect(!connection.isConnecting)
        #expect(connection.error == nil)
    }
}
