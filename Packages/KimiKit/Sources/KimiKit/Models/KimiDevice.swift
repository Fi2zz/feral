import Foundation

/// 云端 `/v1/remote/devices` 设备模型（K6 建立供诊断层使用，K7 `KimiDeviceService` 直接复用）。
public struct KimiDevice: Codable, Equatable, Identifiable, Sendable {
    public var deviceID: String
    public var alias: String
    public var status: String
    public var platform: String?
    public var clientVersion: String?
    public var localBaseURL: String?
    public var lastRemoteAccessAt: Date?

    public init(
        deviceID: String,
        alias: String = "",
        status: String = "offline",
        platform: String? = nil,
        clientVersion: String? = nil,
        localBaseURL: String? = nil,
        lastRemoteAccessAt: Date? = nil
    ) {
        self.deviceID = deviceID
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alias = trimmedAlias.isEmpty
            ? (deviceID.isEmpty ? "Kimi 电脑" : String(deviceID.suffix(6)))
            : alias
        self.status = status.isEmpty ? "offline" : status
        self.platform = platform
        self.clientVersion = clientVersion
        self.localBaseURL = localBaseURL
        self.lastRemoteAccessAt = lastRemoteAccessAt
    }

    public var id: String { deviceID }
    public var isOnline: Bool { status == "online" }

    private enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case fallbackId = "id"
        case alias, status, platform
        case clientVersion = "client_version"
        case clientVersionCamel = "clientVersion"
        case localBaseURL = "local_base_url"
        case localBaseURLCamel = "localBaseURL"
        case lastRemoteAccessAt = "last_remote_access_at"
        case lastRemoteAccessAtCamel = "lastRemoteAccessAt"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            deviceID: c.decodeLenientString(forKey: .deviceID) ?? c.decodeLenientString(forKey: .fallbackId) ?? "",
            alias: c.decodeStrictString(forKey: .alias) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? "offline",
            platform: c.decodeStrictString(forKey: .platform),
            clientVersion: c.decodeStrictString(forKey: .clientVersion) ?? c.decodeStrictString(forKey: .clientVersionCamel),
            localBaseURL: c.decodeStrictString(forKey: .localBaseURL) ?? c.decodeStrictString(forKey: .localBaseURLCamel),
            lastRemoteAccessAt: c.decodeLenientDate(forKey: .lastRemoteAccessAt)
                ?? c.decodeLenientDate(forKey: .lastRemoteAccessAtCamel)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(alias, forKey: .alias)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(clientVersion, forKey: .clientVersion)
        try c.encodeIfPresent(localBaseURL, forKey: .localBaseURL)
        try c.encodeIfPresent(lastRemoteAccessAt, forKey: .lastRemoteAccessAt)
    }
}

public struct KimiDeviceList: Codable, Equatable, Sendable {
    public var devices: [KimiDevice]
    public var maxDevices: Int?

    public init(devices: [KimiDevice] = [], maxDevices: Int? = nil) {
        self.devices = devices
        self.maxDevices = maxDevices
    }

    private enum CodingKeys: String, CodingKey {
        case devices
        case maxDevices = "max_devices"
        case maxDevicesCamel = "maxDevices"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            devices: c.decodeLossyArray(KimiDevice.self, forKey: .devices),
            maxDevices: c.decodeLenientInt(forKey: .maxDevices) ?? c.decodeLenientInt(forKey: .maxDevicesCamel)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(devices, forKey: .devices)
        try c.encodeIfPresent(maxDevices, forKey: .maxDevices)
    }
}
