import Foundation
import SwiftusLLM

enum ChatModelCatalogError: Error, Equatable {
    case invalidResponse
    case http(Int)
    case invalidPayload
}

enum ChatModelCatalogFetchResult: Equatable, Sendable {
    case updated(models: [ChatModel], etag: String?)
    case notModified
}

/// 从 models.dev 拉取 OpenCode Go 的模型目录。
struct ChatModelCatalogClient: Sendable {
    static let endpoint = URL(string: "https://models.dev/api.json")!

    var session: URLSession = .shared

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetch(etag: String?) async throws -> ChatModelCatalogFetchResult {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }

        guard let http = response as? HTTPURLResponse else {
            throw ChatModelCatalogError.invalidResponse
        }
        switch http.statusCode {
        case 304:
            return .notModified
        case 200:
            let models = try ChatModelsDevMapper.models(from: data)
            return .updated(models: models, etag: http.value(forHTTPHeaderField: "ETag"))
        default:
            throw ChatModelCatalogError.http(http.statusCode)
        }
    }
}

/// 把 models.dev 的 `opencode-go` 数据过滤并映射成 App 的 `ChatModel`。
enum ChatModelsDevMapper {
    static let providerID = "opencode-go"
    static let defaultModelID = "deepseek-v4.1-flash"

    private static let curatedNotes: [String: String] = Dictionary(
        uniqueKeysWithValues: ChatProviderProfile.openCodeGo.models.map { ($0.id, $0.note) }
    )

    static func models(from data: Data) throws -> [ChatModel] {
        let root: ModelsDevRoot
        do {
            root = try JSONDecoder().decode(ModelsDevRoot.self, from: data)
        } catch {
            throw ChatModelCatalogError.invalidPayload
        }

        let mapped = root.provider.models.compactMap { key, raw -> ChatModel? in
            let id = (raw.id ?? key).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            if raw.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "deprecated" {
                return nil
            }
            guard let apiStyle = apiStyle(forNpm: raw.provider?.npm) else { return nil }

            let name = raw.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = name.isEmpty ? id : name
            let acceptsImages = raw.modalities?.input?.contains("image") ?? raw.attachment ?? false
            let efforts = reasoningEfforts(from: raw.reasoningOptions)
            let note = curatedNotes[id]
                ?? derivedNote(acceptsImages: acceptsImages, context: raw.limit?.context)
            let contextLimit = raw.limit?.context.flatMap { $0 > 0 ? $0 : nil }

            return ChatModel(
                id: id,
                title: title,
                note: note,
                apiStyle: apiStyle,
                reasoningEfforts: efforts,
                acceptsImages: acceptsImages,
                contextLimit: contextLimit ?? ChatProviderProfile.openCodeGo.models
                    .first(where: { $0.id == id })?.contextLimit
            )
        }

        guard !mapped.isEmpty else {
            throw ChatModelCatalogError.invalidPayload
        }
        return sorted(mapped)
    }

    private static func apiStyle(forNpm npm: String?) -> LlmApiStyle? {
        guard let npm = npm?.trimmingCharacters(in: .whitespacesAndNewlines), !npm.isEmpty else {
            return .chat
        }
        switch npm {
        case "@ai-sdk/openai":
            return .responses
        case "@ai-sdk/openai-compatible":
            return .chat
        default:
            return nil
        }
    }

    private static func reasoningEfforts(
        from options: [ModelsDevReasoningOption]?
    ) -> [ReasoningEffort] {
        guard let options else { return [] }
        let values = options
            .filter { $0.type == "effort" }
            .flatMap { $0.values ?? [] }
        return ReasoningEffort.allCases.filter { values.contains($0.rawValue) }
    }

    private static func derivedNote(acceptsImages: Bool, context: Int?) -> String {
        let capability = acceptsImages ? "支持图片" : "纯文本"
        guard let context, context > 0 else { return capability }
        let contextText: String
        if context >= 1_000_000 {
            contextText = "\(context / 1_000_000)M"
        } else if context >= 1_000 {
            contextText = "\(context / 1_000)K"
        } else {
            contextText = "\(context)"
        }
        return "\(contextText) 上下文，\(capability)"
    }

    private static func sorted(_ models: [ChatModel]) -> [ChatModel] {
        var seen = Set<String>()
        let unique = models.filter { seen.insert($0.id).inserted }
        let rest = unique
            .filter { $0.id != defaultModelID }
            .sorted { $0.id < $1.id }
        if let defaultModel = unique.first(where: { $0.id == defaultModelID }) {
            return [defaultModel] + rest
        }
        return rest
    }
}

private struct ModelsDevRoot: Decodable {
    let provider: ModelsDevProvider

    private enum CodingKeys: String, CodingKey {
        case provider = "opencode-go"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(ModelsDevProvider.self, forKey: .provider)
    }
}

private struct ModelsDevProvider: Decodable {
    let models: [String: ModelsDevModel]

    private enum CodingKeys: String, CodingKey {
        case models
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        models = try container.decodeIfPresent([String: ModelsDevModel].self, forKey: .models) ?? [:]
    }
}

private struct ModelsDevModel: Decodable {
    let id: String?
    let name: String?
    let attachment: Bool?
    let status: String?
    let modalities: ModelsDevModalities?
    let reasoningOptions: [ModelsDevReasoningOption]?
    let limit: ModelsDevLimit?
    let provider: ModelsDevModelProvider?

    private enum CodingKeys: String, CodingKey {
        case id, name, attachment, status, modalities, limit, provider
        case reasoningOptions = "reasoning_options"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try? container.decode(String.self, forKey: .id)
        name = try? container.decode(String.self, forKey: .name)
        attachment = try? container.decode(Bool.self, forKey: .attachment)
        status = try? container.decode(String.self, forKey: .status)
        modalities = try? container.decode(ModelsDevModalities.self, forKey: .modalities)
        reasoningOptions = try? container.decode([ModelsDevReasoningOption].self, forKey: .reasoningOptions)
        limit = try? container.decode(ModelsDevLimit.self, forKey: .limit)
        provider = try? container.decode(ModelsDevModelProvider.self, forKey: .provider)
    }
}

private struct ModelsDevModalities: Decodable {
    let input: [String]?

    private enum CodingKeys: String, CodingKey {
        case input
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        input = try? container.decode([String].self, forKey: .input)
    }
}

private struct ModelsDevReasoningOption: Decodable {
    let type: String?
    let values: [String]?

    private enum CodingKeys: String, CodingKey {
        case type, values
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decode(String.self, forKey: .type)
        values = try? container.decode([String].self, forKey: .values)
    }
}

private struct ModelsDevLimit: Decodable {
    let context: Int?

    private enum CodingKeys: String, CodingKey {
        case context
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        context = try? container.decode(Int.self, forKey: .context)
    }
}

private struct ModelsDevModelProvider: Decodable {
    let npm: String?

    private enum CodingKeys: String, CodingKey {
        case npm
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        npm = try? container.decode(String.self, forKey: .npm)
    }
}
