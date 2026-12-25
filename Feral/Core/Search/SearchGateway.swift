import FeralSharedVoice
import FeralSharedCore
import Foundation

/// 搜索网关：DeepSeek 优先，空结果或失败回退 Exa，再回退 Parallel。
/// DeepSeek 一次带回正文；Exa / Parallel 搜索后再抓前两条正文。
struct SearchGateway {
    let deepSeekKey: String?
    let exaKey: String?
    let parallelKey: String?
    let session: URLSession
    let fetchCount: Int
    let maxCharacters: Int

    init(
        deepSeekKey: String? = nil,
        exaKey: String?,
        parallelKey: String?,
        session: URLSession = .shared,
        fetchCount: Int = 2,
        maxCharacters: Int = 3000
    ) {
        self.deepSeekKey = deepSeekKey
        self.exaKey = exaKey
        self.parallelKey = parallelKey
        self.session = session
        self.fetchCount = fetchCount
        self.maxCharacters = maxCharacters
    }

    func search(_ query: String, limit: Int = 5, sessionID: UUID) async throws -> SearchBundle {
        var errors: [String] = []

        if let key = deepSeekKey, !key.isEmpty {
            do {
                let bundle = try await deepSeek(key, query: query, limit: limit)
                if !bundle.isEmpty { return bundle }
                errors.append("DeepSeek：没有结果")
            } catch {
                errors.append("DeepSeek：\(DeepSeekVoiceErrorText.message(for: error))")
            }
        }

        if let bundle = await exa(query, limit: limit), !bundle.hits.isEmpty {
            return bundle
        } else {
            errors.append("Exa：没有结果或请求失败")
        }

        do {
            return try await parallel(query, limit: limit, sessionID: sessionID)
        } catch {
            errors.append("Parallel：\(error.localizedDescription)")
        }

        throw SearchGatewayError.allFailed(errors)
    }

    private func deepSeek(_ key: String, query: String, limit: Int) async throws -> SearchBundle {
        let provider = DeepSeekSearchProvider(apiKey: key, session: session)
        return try await provider.search(
            query,
            limit: limit,
            fetchCount: fetchCount,
            maxCharacters: maxCharacters
        )
    }

    private func exa(_ query: String, limit: Int) async -> SearchBundle? {
        do {
            let provider = ExaSearchProvider(apiKey: exaKey, session: session)
            let hits = try await provider.search(query, limit: limit)
            guard !hits.isEmpty else { return nil }
            let urls = hits.prefix(fetchCount).map(\.url).filter { !$0.isEmpty }
            let pages = urls.isEmpty
                ? []
                : ((try? await provider.fetch(Array(urls), maxCharacters: maxCharacters)) ?? [])
            return SearchBundle(hits: hits, pages: pages)
        } catch {
            return nil
        }
    }

    private func parallel(_ query: String, limit: Int, sessionID: UUID) async throws -> SearchBundle {
        let provider = ParallelSearchProvider(apiKey: parallelKey, session: session)
        let hits = try await provider.search(query, limit: limit, sessionID: sessionID)
        let urls = hits.prefix(fetchCount).map(\.url).filter { !$0.isEmpty }
        let pages = urls.isEmpty
            ? []
            : ((try? await provider.fetch(Array(urls), maxCharacters: maxCharacters)) ?? [])
        return SearchBundle(hits: hits, pages: pages)
    }
}

extension SearchGateway {
    /// 主对话与子代理共用的装配点：Key 全部来自钥匙串。
    static func fromSavedKeys() -> SearchGateway {
        SearchGateway(
            deepSeekKey: DeepSeekKeyStore.savedKey(),
            exaKey: SearchKeyStore.savedKey(account: SearchKeyStore.exaKey),
            parallelKey: SearchKeyStore.savedKey(account: SearchKeyStore.parallelKey)
        )
    }
}

enum SearchGatewayError: LocalizedError {
    case allFailed([String])

    var errorDescription: String? {
        switch self {
        case .allFailed(let reasons):
            "所有搜索源都失败了：（\(reasons.joined(separator: "；"))）"
        }
    }
}
