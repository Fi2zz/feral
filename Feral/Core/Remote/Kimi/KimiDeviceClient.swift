import Foundation

nonisolated struct KimiDevice: Decodable, Equatable, Identifiable, Sendable {
    var deviceID: String
    var alias: String
    var status: String
    var platform: String?
    var clientVersion: String?
    var localBaseURL: String?

    var id: String { deviceID }
    var isOnline: Bool { status == "online" }

    private enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case alias
        case status
        case platform
        case clientVersion = "client_version"
        case localBaseURL = "local_base_url"
    }
}

nonisolated struct KimiDeviceList: Decodable, Equatable, Sendable {
    var devices: [KimiDevice]
    var maxDevices: Int?

    private enum CodingKeys: String, CodingKey {
        case devices
        case maxDevices = "max_devices"
    }
}

extension KimiDevice {
    func server(relayOrigin: String = KimiRelay.origin) -> RemoteServer {
        RemoteServer(
            id: "kimi-\(deviceID)",
            name: alias,
            url: relayOrigin,
            token: "",
            provider: .kimiCode,
            deviceID: deviceID
        )
    }
}

nonisolated struct KimiDeviceClient {
    var session: URLSession
    var auth: KimiAuthStore
    var relayOrigin: URL

    init(
        session: URLSession = .kimi,
        auth: KimiAuthStore = .shared,
        relayOrigin: URL = URL(string: KimiRelay.origin)!
    ) {
        self.session = session
        self.auth = auth
        self.relayOrigin = relayOrigin
    }

    func devices() async throws -> KimiDeviceList {
        var token: String
        do {
            token = try await auth.bearerToken()
        } catch {
            throw RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
        }
        var (data, status) = try await fetch(token: token)
        if status == 401 {
            do {
                token = try await auth.bearerToken(forceRefresh: true)
            } catch {
                throw RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
            }
            (data, status) = try await fetch(token: token)
        }
        guard status == 200 else {
            throw KimiError.map(status: status, data: data)
        }
        do {
            return try JSONDecoder().decode(KimiDeviceList.self, from: data)
        } catch {
            throw RemoteError("Kimi 设备列表格式无法识别。")
        }
    }

    private func fetch(token: String) async throws -> (Data, Int) {
        var request = URLRequest(url: relayOrigin.appending(path: "v1/remote/devices"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

extension URLSession {
    /// 远程 Kimi 请求共用的短超时会话；不复用缓存和 Cookie。
    nonisolated static let kimi: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 35
        return URLSession(configuration: configuration)
    }()
}

extension KimiDevice {
    /// 选中设备时先落钥匙串，再切换当前电脑；否则下次读列表就没了。
    func savedServer(store: RemoteServerStore = RemoteServerStore()) throws -> RemoteServer {
        let server = server()
        try store.upsert(server)
        return server
    }
}
