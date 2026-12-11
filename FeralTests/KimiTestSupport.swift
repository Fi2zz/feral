import Foundation

@testable import Feral

final class TestKimiCredentialStore: KimiCredentialStore, @unchecked Sendable {
    var credential: KimiCredential?
    init(_ credential: KimiCredential? = nil) { self.credential = credential }
    func load() throws -> KimiCredential? { credential }
    func save(_ credential: KimiCredential) throws { self.credential = credential }
    func clear() throws { credential = nil }
}

final class TestKimiAuthHTTP: KimiAuthHTTP, @unchecked Sendable {
    var response = Data(#"""
    {"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"Bearer"}
    """#.utf8)
    private(set) var calls = 0

    func postForm(
        path: String,
        fields: [String: String],
        headers: [String: String],
        allowErrorStatus: Bool
    ) async throws -> Data {
        calls += 1
        return response
    }
}

func testKimiCredential(
    refresh: String = "refresh-1",
    expiresAt: Date = Date().addingTimeInterval(3_600)
) -> KimiCredential {
    KimiCredential(
        refreshToken: refresh,
        accessToken: "access-1",
        expiresAt: expiresAt,
        tokenType: "Bearer"
    )
}

func testKimiServer(deviceID: String = "dev-1") -> RemoteServer {
    RemoteServer(
        id: "kimi-\(deviceID)",
        name: "Mac",
        url: KimiRelay.origin,
        token: "",
        provider: .kimiCode,
        deviceID: deviceID
    )
}

final class FakeKimiTransport: KimiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var sentStorage: [String] = []
    private(set) var openURL: URL?
    private(set) var openHeaders: [String: String] = [:]
    private(set) var openCount = 0

    var sent: [String] {
        lock.lock(); defer { lock.unlock() }
        return sentStorage
    }

    func open(url: URL, headers: [String: String]) async throws {
        lock.lock()
        openURL = url
        openHeaders = headers
        openCount += 1
        lock.unlock()
    }

    func frames() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }
    }

    func send(_ text: String) async throws {
        lock.lock()
        sentStorage.append(text)
        lock.unlock()
    }

    func close() async {}

    func push(_ text: String) {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield(text)
    }

    func fail(_ error: any Error) {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.finish(throwing: error)
    }
}
