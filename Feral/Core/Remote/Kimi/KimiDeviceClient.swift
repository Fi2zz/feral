import Foundation
import KimiKit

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

    /// 选中设备时先落钥匙串，再切换当前电脑；否则下次读列表就没了。
    func savedServer(store: RemoteServerStore = RemoteServerStore()) throws -> RemoteServer {
        try savedServer(store: store, relayOrigin: KimiRelay.origin)
    }

    /// 按当前账号区服（.com / .ai）保存对应 relay origin。
    func savedServer(
        store: RemoteServerStore = RemoteServerStore(),
        relayOrigin: String
    ) throws -> RemoteServer {
        let server = server(relayOrigin: relayOrigin)
        try store.upsert(server)
        return server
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

/// 云端 `/v1/remote/devices` 列表薄封装（Bearer refresh token；401 强刷一次；支持 `.com` / `.ai` region）。
/// KAP 本机设备管理走 `KimiFeatureAPI` 的 `KimiDeviceService` 转发方法。
nonisolated struct KimiDeviceClient {
    var session: URLSession
    var auth: KimiAuthStore
    var relayOrigin: URL?

    init(
        session: URLSession = .kimi,
        auth: KimiAuthStore = .shared,
        relayOrigin: URL? = nil
    ) {
        self.session = session
        self.auth = auth
        self.relayOrigin = relayOrigin
    }

    func devices() async throws -> KimiDeviceList {
        let base: URL
        if let relayOrigin {
            base = relayOrigin
        } else {
            let origin = await auth.currentRegion().relayOrigin
            guard let url = URL(string: origin) else {
                throw RemoteError("Kimi relay 地址无效。")
            }
            base = url
        }
        guard KimiRelay.isOfficial(base) else {
            throw RemoteError("Kimi relay 地址无效。")
        }

        var token: String
        do {
            token = try await auth.bearerToken()
        } catch {
            if KimiBridgeError.isCancellation(error) { throw CancellationError() }
            throw RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
        }
        var (data, status) = try await fetch(base: base, token: token)
        if status == 401 {
            do {
                token = try await auth.bearerToken(forceRefresh: true)
            } catch {
                if KimiBridgeError.isCancellation(error) { throw CancellationError() }
                throw RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
            }
            (data, status) = try await fetch(base: base, token: token)
        }
        guard status == 200 else {
            throw KimiBridgeError.envelopeMap(status: status, data: data)
        }
        do {
            // 兼容裸 {devices, max_devices} 与 {code:0, data:{devices,...}} 两种形态
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if let object, object["devices"] != nil {
                return try JSONDecoder().decode(KimiDeviceList.self, from: data)
            }
            if let inner = object?["data"] as? [String: Any], JSONSerialization.isValidJSONObject(inner) {
                let innerData = try JSONSerialization.data(withJSONObject: inner)
                return try JSONDecoder().decode(KimiDeviceList.self, from: innerData)
            }
            throw RemoteError("Kimi 设备列表格式无法识别。")
        } catch let remote as RemoteError {
            throw remote
        } catch {
            throw RemoteError("Kimi 设备列表格式无法识别。")
        }
    }

    // MARK: - 云端设备管理（Cookie 鉴权）

    func rename(id: String, alias: String) async throws {
        let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONSerialization.data(withJSONObject: ["alias": clean])
        _ = try await cloudDeviceRequest(
            id: id, method: "PATCH", body: body, contentType: "application/json"
        )
    }

    func delete(id: String) async throws {
        _ = try await cloudDeviceRequest(id: id, method: "DELETE", body: nil, contentType: nil)
    }

    func deactivate(id: String) async throws {
        _ = try await cloudDeviceRequest(
            id: id, method: "POST", body: Data("{}".utf8), contentType: "application/json",
            suffix: "/deactivate"
        )
    }

    private func cloudDeviceRequest(
        id: String,
        method: String,
        body: Data?,
        contentType: String?,
        suffix: String = ""
    ) async throws -> Data {
        let base: URL
        if let relayOrigin {
            base = relayOrigin
        } else {
            let origin = await auth.currentRegion().relayOrigin
            guard let url = URL(string: origin) else {
                throw RemoteError("Kimi relay 地址无效。")
            }
            base = url
        }
        guard KimiRelay.isOfficial(base) else {
            throw RemoteError("Kimi relay 地址无效。")
        }
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw RemoteError("缺少设备 id。")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedID = cleanID.addingPercentEncoding(withAllowedCharacters: allowed) ?? cleanID
        let url = base
            .appending(path: "v1/remote/devices/\(encodedID)\(suffix)")

        var cookie = try await cookieHeader()
        var (data, status) = try await performCloud(
            url: url, method: method, body: body, contentType: contentType, cookie: cookie
        )
        if status == 401 {
            cookie = try await auth.exchangeSessionCookie()
            (data, status) = try await performCloud(
                url: url, method: method, body: body, contentType: contentType, cookie: cookie
            )
        }
        guard (200..<300).contains(status) else {
            throw KimiBridgeError.envelopeMap(status: status, data: data)
        }
        return data
    }

    private func cookieHeader() async throws -> String {
        do {
            return try await auth.exchangeSessionCookie()
        } catch {
            if KimiBridgeError.isCancellation(error) { throw CancellationError() }
            throw error
        }
    }

    private func performCloud(
        url: URL, method: String, body: Data?, contentType: String?, cookie: String
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            if KimiBridgeError.isCancellation(error) { throw CancellationError() }
            throw error
        }
    }

    private func fetch(base: URL, token: String) async throws -> (Data, Int) {
        var request = URLRequest(url: base.appending(path: "v1/remote/devices"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            if KimiBridgeError.isCancellation(error) { throw CancellationError() }
            throw error
        }
    }
}

extension KimiDeviceClient: KimiDeviceLoading {}
