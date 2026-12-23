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
            hasJSONObjectBody: code != nil || data != nil || details != nil || msg != nil,
            isRelayErrorObject: false,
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
        let rawText = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let msg: String?
        if let envelopeMsg = object?["msg"] as? String {
            msg = envelopeMsg
        } else if let nestedMessage {
            msg = nestedMessage
        } else if let topMessage = object?["message"] as? String {
            msg = topMessage
        } else if let rawText, !rawText.isEmpty, object == nil {
            msg = rawText
        } else {
            msg = nil
        }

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
            hasJSONObjectBody: object != nil,
            isRelayErrorObject: nestedError != nil,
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
        } else if let data, !(data is NSNull), JSONSerialization.isValidJSONObject(data),
                  let bytes = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) {
            dataString = String(data: bytes, encoding: .utf8)
        } else {
            dataString = nil
        }

        return classify(
            httpStatus: httpStatus,
            code: envelopeCode,
            msg: msg,
            dataString: dataString,
            detailsString: detailsJSON,
            isEnvelope: isEnvelope || envelopeCode != nil,
            hasJSONObjectBody: isEnvelope || envelopeCode != nil,
            isRelayErrorObject: false,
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
        hasJSONObjectBody: Bool,
        isRelayErrorObject: Bool,
        endpointHint: String?
    ) -> KimiError {
        let trimmedMsg = msg?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMsg = (trimmedMsg?.isEmpty == false) ? trimmedMsg : nil

        let kind: Kind
        if let explicitKind = explicitKind(forCode: code) {
            kind = explicitKind
        } else if isRelayOfflineMessage(resolvedMsg, httpStatus: httpStatus, isRelayErrorObject: isRelayErrorObject) {
            kind = .relayOffline
        } else if httpStatus == 401 {
            // 40111/40112/40113 已在 explicitKind 处理，其余 HTTP 401 视为登录失效
            kind = .authExpired
        } else if (httpStatus == 404 || httpStatus == 405),
                  code == nil,
                  !isEnvelope,
                  !isRelayErrorObject {
            kind = .endpointUnavailable
        } else if (httpStatus == 502 || httpStatus == 503), !hasJSONObjectBody {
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
        case 40111, 40112: return .modelAuthError
        case 40113: return .modelNotResolved
        case 40923: return .titleUnavailable
        case 40913...40920: return .goalConflict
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

    private static func isRelayOfflineMessage(_ msg: String?, httpStatus: Int, isRelayErrorObject: Bool) -> Bool {
        guard let lowered = msg?.lowercased(), !lowered.isEmpty else { return false }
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
        return lowered.contains("offline") && (httpStatus == 404 || isRelayErrorObject)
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
