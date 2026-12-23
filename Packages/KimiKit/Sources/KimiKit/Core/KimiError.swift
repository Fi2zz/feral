import Foundation

/// Kimi KAP / relay / OAuth 统一错误模型。
public struct KimiError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        case sessionBusy
        case sessionOccupied
        case sessionStale
        case promptConflict
        case interactionEnded
        case approvalExpired
        case questionExpired
        case interactionNotFound
        case attachmentExpired
        case promptBodyTooLarge
        case uploadTooLarge
        case turnNotContinuable
        case undoUnavailable
        case agentNotClosable
        case worktreeStateInvalid
        case sessionNotFound
        case authExpired
        case modelAuthError
        case modelNotResolved
        case endpointUnavailable
        case tunnelTimeoutOrBusy
        case relayOffline
        case titleUnavailable
        case goalConflict
        case invalidResponse
        case unsupportedCapability
        case other
    }

    public var code: Int?
    public var message: String
    public var httpStatus: Int
    public var semanticStatus: Int
    public var detailsJSON: String?
    /// 错误信封 `data` 原始 JSON 字符串（专用于 `40911` 的 `data.reason` 等）。
    public var dataJSON: String?
    public var kind: Kind
    public var isRetryableNetwork: Bool

    public init(
        code: Int? = nil,
        message: String,
        httpStatus: Int = 0,
        semanticStatus: Int? = nil,
        detailsJSON: String? = nil,
        dataJSON: String? = nil,
        kind: Kind = .other,
        isRetryableNetwork: Bool? = nil
    ) {
        self.code = code
        self.message = message
        self.httpStatus = httpStatus
        self.semanticStatus = semanticStatus ?? Self.computeSemanticStatus(httpStatus: httpStatus, code: code)
        self.detailsJSON = detailsJSON
        self.dataJSON = dataJSON
        self.kind = kind
        self.isRetryableNetwork = isRetryableNetwork ?? (kind == .tunnelTimeoutOrBusy)
    }

    public var description: String {
        "KimiError(kind: \(kind.rawValue), code: \(code.map(String.init) ?? "nil"), httpStatus: \(httpStatus), message: \(message))"
    }

    public var errorDescription: String? {
        message
    }

    /// 审批/提问是否已结束或过期（仅 `[40902, 40404, 41001, 41002]`；`40901`/`40931` 绝不为 true）。
    public var isInteractionGone: Bool {
        [40902, 40404, 41001, 41002].contains(code ?? Int.min)
    }

    /// 版本或能力 flag 门不满足（客户端本地拦截，未发网络请求）；调用方可据此隐藏入口。
    public var isUnsupportedCapability: Bool {
        kind == .unsupportedCapability
    }

    /// `40911` 不可撤销的具体原因（从错误信封 `data.reason` 读取，不在 `details`）。
    public var undoUnavailableReason: String? {
        guard code == 40911,
              let dataJSON,
              let data = dataJSON.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        return json["reason"]?.stringValue
    }

    public var details: JSONValue? {
        guard let detailsJSON, let data = detailsJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    public var data: JSONValue? {
        guard let dataJSON, let data = dataJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func fromEnvelope(
        httpStatus: Int,
        code: Int?,
        msg: String?,
        details: JSONValue?,
        data: JSONValue?,
        endpoint: String?
    ) -> KimiError {
        let detailsString = encodeJSONString(details)
        let dataString = data != .null ? encodeJSONString(data) : nil
        return classify(
            httpStatus: httpStatus,
            code: code,
            msg: msg,
            dataString: dataString,
            detailsString: detailsString,
            isEnvelope: code != nil,
            isJSONObjectBody: true,
            isRelayErrorObject: false,
            isFastifyDefaultNotFound: false,
            rawBody: nil,
            endpointHint: endpoint
        )
    }

    public static func fromHTTP(
        httpStatus: Int,
        body: Data,
        endpoint: String?
    ) -> KimiError {
        let object = (try? JSONSerialization.jsonObject(with: body, options: [])) as? [String: Any]
        let code = extractInt(object?["code"])
        let nestedError = object?["error"] as? [String: Any]
        let nestedMessage = nestedError?["message"] as? String
        let errorString = object?["error"] as? String
        let rawBody = String(data: body, encoding: .utf8)
        let rawText = rawBody?.trimmingCharacters(in: .whitespacesAndNewlines)

        let msg: String?
        if let envelopeMsg = object?["msg"] as? String {
            msg = envelopeMsg
        } else if let nestedMessage {
            msg = nestedMessage
        } else if let topMessage = object?["message"] as? String {
            msg = topMessage
        } else if let errorString {
            msg = errorString
        } else if let rawText, !rawText.isEmpty, object == nil {
            msg = rawText
        } else {
            msg = nil
        }

        let isFastifyDefaultNotFound = extractInt(object?["statusCode"]) == 404
            && errorString?.lowercased() == "not found"

        var detailsString: String? = nil
        if let details = object?["details"], !(details is NSNull),
           JSONSerialization.isValidJSONObject(details),
           let detailsData = try? JSONSerialization.data(withJSONObject: details, options: [.sortedKeys]) {
            detailsString = String(data: detailsData, encoding: .utf8)
        }

        var dataString: String? = nil
        if let dataObj = object?["data"], !(dataObj is NSNull) {
            if JSONSerialization.isValidJSONObject(dataObj),
               let dataBytes = try? JSONSerialization.data(withJSONObject: dataObj, options: [.sortedKeys]) {
                dataString = String(data: dataBytes, encoding: .utf8)
            } else if let scalar = dataObj as? String {
                dataString = encodeJSONString(.string(scalar))
            }
        }

        return classify(
            httpStatus: httpStatus,
            code: code,
            msg: msg,
            dataString: dataString,
            detailsString: detailsString,
            isEnvelope: code != nil,
            isJSONObjectBody: object != nil,
            isRelayErrorObject: nestedError != nil,
            isFastifyDefaultNotFound: isFastifyDefaultNotFound,
            rawBody: rawBody,
            endpointHint: endpoint
        )
    }

    /// Plan K1 纯函数分类入口（`data` 接受 Foundation 字典/数组或 `JSONValue`）。
    public static func map(
        httpStatus: Int,
        envelopeCode: Int?,
        msg: String?,
        data: Any?,
        detailsJSON: String?,
        isEnvelope: Bool,
        endpointHint: String?
    ) -> KimiError {
        let dataString: String?
        if let data = data as? JSONValue {
            dataString = data != .null ? encodeJSONString(data) : nil
        } else if let dict = data as? [String: JSONValue] {
            dataString = encodeJSONString(.object(dict))
        } else if let array = data as? [JSONValue] {
            dataString = encodeJSONString(.array(array))
        } else if let data, !(data is NSNull), JSONSerialization.isValidJSONObject(data),
                  let bytes = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) {
            dataString = String(data: bytes, encoding: .utf8)
        } else if let scalar = data as? String {
            dataString = encodeJSONString(.string(scalar))
        } else {
            dataString = nil
        }

        let resolvedIsEnvelope = isEnvelope || envelopeCode != nil
        return classify(
            httpStatus: httpStatus,
            code: envelopeCode,
            msg: msg,
            dataString: dataString,
            detailsString: detailsJSON,
            isEnvelope: resolvedIsEnvelope,
            isJSONObjectBody: resolvedIsEnvelope,
            isRelayErrorObject: false,
            isFastifyDefaultNotFound: false,
            rawBody: nil,
            endpointHint: endpointHint
        )
    }

    // MARK: - Private

    private static func classify(
        httpStatus: Int,
        code: Int?,
        msg: String?,
        dataString: String?,
        detailsString: String?,
        isEnvelope: Bool,
        isJSONObjectBody: Bool,
        isRelayErrorObject: Bool,
        isFastifyDefaultNotFound: Bool,
        rawBody: String?,
        endpointHint: String?
    ) -> KimiError {
        let trimmedMsg = msg?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMsg = (trimmedMsg?.isEmpty == false) ? trimmedMsg : nil

        let kind: Kind
        if let explicitKind = explicitKind(forCode: code) {
            kind = explicitKind
        } else if isRelayOfflineMessage(
            resolvedMsg,
            httpStatus: httpStatus,
            code: code,
            isRelayErrorObject: isRelayErrorObject,
            rawBody: rawBody
        ) {
            kind = .relayOffline
        } else if httpStatus == 401, code == nil || code == 40101 {
            // 40101/40110/40111/40112/40113 已在 explicitKind 处理；这里仅兜底无 code 的 HTTP 401
            kind = .authExpired
        } else if isEndpointUnavailableBody(
            httpStatus: httpStatus,
            code: code,
            isEnvelope: isEnvelope,
            isFastifyDefaultNotFound: isFastifyDefaultNotFound,
            isJSONObjectBody: isJSONObjectBody,
            rawBody: rawBody
        ) {
            kind = .endpointUnavailable
        } else if isTunnelTimeoutOrBusyBody(
            httpStatus: httpStatus,
            code: code,
            isEnvelope: isEnvelope,
            hasDataOrDetails: dataString != nil || detailsString != nil
        ) {
            kind = .tunnelTimeoutOrBusy
        } else if httpStatus == 413, code != 41307 {
            kind = .uploadTooLarge
        } else {
            kind = .other
        }

        let finalMessage = resolvedMsg ?? defaultMessage(for: kind, httpStatus: httpStatus)
        return KimiError(
            code: code,
            message: finalMessage,
            httpStatus: httpStatus,
            semanticStatus: computeSemanticStatus(httpStatus: httpStatus, code: code),
            detailsJSON: detailsString,
            dataJSON: dataString,
            kind: kind,
            isRetryableNetwork: kind == .tunnelTimeoutOrBusy
        )
    }

    private static func explicitKind(forCode code: Int?) -> Kind? {
        guard let code else { return nil }
        switch code {
        case 40901: return .sessionBusy
        case 40931: return .sessionOccupied
        case 40932: return .sessionStale
        case 40927: return .promptConflict
        case 40902: return .interactionEnded
        case 41001: return .approvalExpired
        case 41002: return .questionExpired
        case 40404: return .interactionNotFound
        case 41003, 40407: return .attachmentExpired
        case 41307: return .promptBodyTooLarge
        case 41301: return .uploadTooLarge
        case 40940: return .turnNotContinuable
        case 40911: return .undoUnavailable
        case 40939: return .agentNotClosable
        case 40943: return .worktreeStateInvalid
        case 40401: return .sessionNotFound
        case 40101: return .authExpired
        case 40110, 40111, 40112: return .modelAuthError
        case 40113: return .modelNotResolved
        case 40923: return .titleUnavailable
        case 40913...40918, 40920: return .goalConflict
        default: return nil
        }
    }

    private static func computeSemanticStatus(httpStatus: Int, code: Int?) -> Int {
        guard let code, code >= 0 else { return httpStatus }
        switch code / 100 {
        case 400, 401, 403, 404, 409, 410, 412, 413, 500:
            return code / 100
        default:
            return httpStatus
        }
    }

    private static func isRelayOfflineMessage(
        _ msg: String?,
        httpStatus: Int,
        code: Int?,
        isRelayErrorObject: Bool,
        rawBody: String?
    ) -> Bool {
        // 有 KAP 业务数字 code 时一律按业务错误处理，即使文案含 offline 也不误判 relay 离线。
        guard code == nil else { return false }

        if let lowered = msg?.lowercased(), !lowered.isEmpty {
            let specificPhrases = [
                "device tunnel is offline",
                "tunnel is offline",
                "tunnel offline",
                "device is offline",
                "device offline",
                "remote control is offline",
            ]
            if specificPhrases.contains(where: { lowered.contains($0) }) {
                return true
            }
            if lowered.contains("offline") && (httpStatus == 404 || isRelayErrorObject) {
                return true
            }
        }

        // 原始 body 兜底检测 relay 离线特征（仍要求无业务 code，由上方 guard 保证）。
        if let rawLowered = rawBody?.lowercased(), rawLowered.contains("device tunnel is offline") {
            return true
        }
        return false
    }

    /// `endpointUnavailable` 收紧判据：无业务 code 的非信封 404/405，且属于 Fastify 默认 404、空体、裸文本 Not Found 或 405。
    private static func isEndpointUnavailableBody(
        httpStatus: Int,
        code: Int?,
        isEnvelope: Bool,
        isFastifyDefaultNotFound: Bool,
        isJSONObjectBody: Bool,
        rawBody: String?
    ) -> Bool {
        guard httpStatus == 404 || httpStatus == 405, code == nil, !isEnvelope else { return false }
        if httpStatus == 405 { return true }
        if isFastifyDefaultNotFound { return true }
        guard let rawBody else { return false }
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if !isJSONObjectBody, trimmed.lowercased().contains("not found") { return true }
        return false
    }

    /// 502/503 网关/隧道裸错误（非 KAP 业务信封）：`fromHTTP` / `fromEnvelope` / `map` 三入口共用。
    /// `msg` 存在不算业务信封（如 `{"msg":"Bad Gateway"}` 或裸文本 `"Bad Gateway"`）。
    private static func isTunnelTimeoutOrBusyBody(
        httpStatus: Int,
        code: Int?,
        isEnvelope: Bool,
        hasDataOrDetails: Bool
    ) -> Bool {
        guard httpStatus == 502 || httpStatus == 503 else { return false }
        return code == nil && !isEnvelope && !hasDataOrDetails
    }

    private static func defaultMessage(for kind: Kind, httpStatus: Int) -> String {
        switch kind {
        case .relayOffline: return "设备离线，或电脑上已关闭远程控制。"
        case .authExpired: return "Kimi 登录已失效，请重新登录。"
        case .tunnelTimeoutOrBusy: return "中转隧道超时或繁忙（远端任务可能仍在运行）。"
        case .uploadTooLarge: return "文件过大，Kimi 不支持上传。"
        case .promptBodyTooLarge: return "消息内容（含图片 base64）过大。"
        case .undoUnavailable: return "当前对话内容暂不支持撤销。"
        case .titleUnavailable: return "暂时无法生成会话标题。"
        case .invalidResponse: return "Kimi 响应格式无法识别。"
        case .unsupportedCapability: return "当前 Kimi Code 版本不支持此操作。"
        default: return "Kimi 请求失败（HTTP \(httpStatus)）。"
        }
    }

    private static func extractInt(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private static func encodeJSONString(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public typealias KimiErrorKind = KimiError.Kind
