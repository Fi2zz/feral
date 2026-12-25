import Foundation
import DeepSeekTools

/// 把包内的结构化错误翻成中文提示。
///
/// 包只给 `feature` / `kind` / `status` / `code` / `message`，这里按功能分 ASR / TTS
/// 给出面向用户的原因；已知原因不重复状态码，服务端原文附在括号里。
public enum DeepSeekVoiceErrorText {
    public static func message(for error: any Error) -> String {
        guard let error = error as? DeepSeekToolsError else {
            return error.localizedDescription
        }
        let reason = reason(for: error)
        let detail = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? reason : "\(reason)（\(detail)）"
    }

    private static func reason(for error: DeepSeekToolsError) -> String {
        switch error.feature {
        case .asr:
            return asrReason(for: error)
        case .tts:
            return ttsReason(for: error)
        case .search:
            return searchReason(for: error)
        }
    }

    private static func asrReason(for error: DeepSeekToolsError) -> String {
        switch error.kind {
        case .http:
            switch error.status {
            case 400:
                return "音频格式不对或缺少文件"
            case 401:
                return "DeepSeek 语音 Key 无效或没有权限"
            case 408:
                return "上传超时"
            case 413:
                return "音频超过 8 MiB"
            case 429:
                return "请求过多，稍后再试"
            case 503:
                return "服务繁忙，稍后再试"
            case 504:
                return "识别超时，稍后再试"
            case let status?:
                return "语音识别失败（HTTP \(status)）"
            case nil:
                return "语音识别失败"
            }
        case .decoding:
            return "识别结果解析失败"
        case .transport:
            return "语音识别请求失败"
        case .server:
            return "语音识别失败"
        case .audio:
            return "音频播放失败"
        }
    }

    private static func searchReason(for error: DeepSeekToolsError) -> String {
        switch error.kind {
        case .http:
            switch error.status {
            case 401:
                return "DeepSeek Key 无效或没有权限"
            case 402:
                return "DeepSeek 账户余额不足"
            case 429:
                return "请求过多，稍后再试"
            case let status?:
                return "搜索请求失败（HTTP \(status)）"
            case nil:
                return "搜索请求失败"
            }
        case .transport:
            return "搜索请求失败"
        case .decoding:
            return "搜索结果解析失败"
        case .server, .audio:
            return "搜索失败"
        }
    }

    private static func ttsReason(for error: DeepSeekToolsError) -> String {
        switch error.kind {
        case .server:
            switch error.code {
            case "invalid_input":
                return "文本为空或格式不对"
            case "content_filter":
                return "内容未通过审核"
            case "input_timeout":
                return "太久没收到文字"
            case "service_error":
                return "服务繁忙，稍后再试"
            case let code?:
                return "语音播报失败（\(code)）"
            case nil:
                return "语音播报失败"
            }
        case .http:
            switch error.status {
            case 401:
                return "DeepSeek 语音 Key 无效或没有权限"
            case 429:
                return "请求过多，稍后再试"
            case 503:
                return "服务繁忙，稍后再试"
            case let status?:
                return "语音播报失败（HTTP \(status)）"
            case nil:
                return "语音播报失败"
            }
        case .audio:
            return "音频播放失败"
        case .transport:
            return "语音播报连接失败"
        case .decoding:
            return "语音播报数据解析失败"
        }
    }
}
