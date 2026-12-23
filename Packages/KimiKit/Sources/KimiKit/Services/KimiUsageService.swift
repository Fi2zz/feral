import Foundation

// MARK: - 展示模型

public struct KimiUsageWindow: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var usedFraction: Double
    public var resetsAt: Date?

    public init(id: String, title: String, usedFraction: Double, resetsAt: Date?) {
        self.id = id
        self.title = title
        self.usedFraction = Self.clamp(usedFraction)
        self.resetsAt = resetsAt
    }

    public init(id: String, title: String, usedRatio: Double, resetAt: Date?) {
        self.init(id: id, title: title, usedFraction: usedRatio, resetsAt: resetAt)
    }

    public var usedRatio: Double { usedFraction }
    public var resetAt: Date? { resetsAt }
    public var clampedFraction: Double { usedFraction }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

public struct KimiExtraUsage: Sendable, Equatable {
    public var balanceCents: Int
    public var totalCents: Int?
    public var monthlyChargeLimitEnabled: Bool?
    public var monthlyChargeLimitCents: Int?
    public var monthlyUsedCents: Int?
    public var currency: String

    public init(
        balanceCents: Int,
        totalCents: Int? = nil,
        monthlyChargeLimitEnabled: Bool? = nil,
        monthlyChargeLimitCents: Int? = nil,
        monthlyUsedCents: Int? = nil,
        currency: String = "CNY"
    ) {
        self.balanceCents = balanceCents
        self.totalCents = totalCents
        self.monthlyChargeLimitEnabled = monthlyChargeLimitEnabled
        self.monthlyChargeLimitCents = monthlyChargeLimitCents
        self.monthlyUsedCents = monthlyUsedCents
        let cleanCurrency = currency.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currency = cleanCurrency.isEmpty ? "CNY" : cleanCurrency
    }

    public var balanceText: String {
        Self.format(cents: balanceCents, currency: currency)
    }

    public var totalText: String? {
        totalCents.map { Self.format(cents: $0, currency: currency) }
    }

    public var monthlyChargeLimitText: String? {
        monthlyChargeLimitCents.map { Self.format(cents: $0, currency: currency) }
    }

    public var monthlyUsedText: String? {
        monthlyUsedCents.map { Self.format(cents: $0, currency: currency) }
    }

    private static func format(cents: Int, currency: String) -> String {
        let amount = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(cents) / 100.0
        )
        if currency.uppercased() == "CNY" { return "¥\(amount)" }
        return "\(currency) \(amount)"
    }
}

public struct KimiUsageSnapshot: Sendable, Equatable {
    public var windows: [KimiUsageWindow]
    public var extraUsage: KimiExtraUsage?
    public var sourceDescription: String

    public init(
        windows: [KimiUsageWindow],
        extraUsage: KimiExtraUsage? = nil,
        sourceDescription: String = "直连读取"
    ) {
        self.windows = windows
        self.extraUsage = extraUsage
        self.sourceDescription = sourceDescription
    }

    public var fiveHour: KimiUsageWindow? { windows.first(where: { $0.id == "5h" }) }
    public var weekly: KimiUsageWindow? { windows.first(where: { $0.id == "7d" }) }
    public var monthTotal: KimiUsageWindow? { windows.first(where: { $0.id == "monthTotal" }) }
    public var monthCode: KimiUsageWindow? { windows.first(where: { $0.id == "monthCode" }) }
}

// MARK: - 错误与 KAP 用量抽象

public enum KimiUsageError: Error, Equatable, Sendable, LocalizedError {
    case notLoggedIn
    case unauthorized
    case unsupported
    case frozen
    case http(Int)
    case invalidResponse
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "登录 Kimi 后可查看用量。"
        case .unauthorized: return "Kimi 登录已失效，请重新登录。"
        case .unsupported: return "当前账号没有可显示的 Kimi Code 额度。"
        case .frozen: return "本月额度已冻结，额度重置或升级后可恢复。"
        case let .http(status): return "读取 Kimi 用量失败（HTTP \(status)）。"
        case .invalidResponse: return "Kimi 返回的用量数据看不懂，请稍后再试。"
        case let .transport(message): return "读取 Kimi 用量失败：\(message)"
        }
    }

    /// 将 KAP / Auth / 网络错误桥接为 UI 既有的 `KimiUsageError` 分类。
    public static func mapped(from error: any Error) -> KimiUsageError {
        if let usageError = error as? KimiUsageError { return usageError }
        if let authError = error as? KimiAuthError {
            switch authError {
            case .notLoggedIn: return .notLoggedIn
            case .unauthorized: return .unauthorized
            default: return .transport(error.localizedDescription)
            }
        }
        if let kimiError = error as? KimiError {
            if kimiError.kind == .authExpired || (kimiError.httpStatus == 401 && kimiError.kind != .modelAuthError) {
                return .unauthorized
            }
            if kimiError.kind == .unsupportedCapability || kimiError.kind == .endpointUnavailable {
                return .unsupported
            }
            if kimiError.kind == .invalidResponse {
                return .invalidResponse
            }
            if !kimiError.message.isEmpty {
                return .transport(kimiError.message)
            }
            if kimiError.httpStatus > 0 {
                return .http(kimiError.httpStatus)
            }
        }
        return .transport(error.localizedDescription)
    }
}

/// KAP `GET /api/v1/oauth/usage` 的 `data` JSON 提供者（KimiRESTClient 与 KimiHTTPClient 均已实现）。
public protocol KimiKAPUsageProviding: Sendable {
    func fetchKAPUsageJSON(provider: String?) async throws -> JSONValue
}

extension KimiRESTClient: KimiKAPUsageProviding {}

extension KimiHTTPClient: KimiKAPUsageProviding {
    public func fetchKAPUsageJSON(provider: String? = nil) async throws -> JSONValue {
        var query: [URLQueryItem] = []
        let cleanProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanProvider.isEmpty {
            query.append(URLQueryItem(name: "provider", value: cleanProvider))
        }
        return try await envelope(JSONValue.self, "/api/v1/oauth/usage", query: query)
    }
}

// MARK: - 配额重置卡模型

public struct KimiQuotaResetCard: Sendable, Equatable, Identifiable {
    public var id: String
    public var cardName: String
    public var status: String
    public var expiredAt: Date?
    public var usedAt: Date?

    public init(
        id: String,
        cardName: String,
        status: String,
        expiredAt: Date? = nil,
        usedAt: Date? = nil
    ) {
        self.id = id
        self.cardName = cardName
        self.status = status
        self.expiredAt = expiredAt
        self.usedAt = usedAt
    }
}

public struct KimiQuotaResetCardsPage: Sendable, Equatable {
    public var availableCards: [KimiQuotaResetCard]
    public var historyCards: [KimiQuotaResetCard]
    public var nextPageToken: String?

    public init(
        availableCards: [KimiQuotaResetCard] = [],
        historyCards: [KimiQuotaResetCard] = [],
        nextPageToken: String? = nil
    ) {
        self.availableCards = availableCards
        self.historyCards = historyCards
        self.nextPageToken = nextPageToken
    }
}

public struct KimiQuotaCardEligibility: Sendable, Equatable {
    public var usable: Bool
    public var reason: String
    public var isLegacyPlan: Bool
    public var resetCode5h: Bool
    public var resetCode7d: Bool

    public init(
        usable: Bool,
        reason: String = "none",
        isLegacyPlan: Bool = false,
        resetCode5h: Bool = false,
        resetCode7d: Bool = false
    ) {
        self.usable = usable
        self.reason = reason
        self.isLegacyPlan = isLegacyPlan
        self.resetCode5h = resetCode5h
        self.resetCode7d = resetCode7d
    }

    public var reasonText: String {
        if usable { return "可使用" }
        switch reason {
        case "not_paid_member": return "当前不是付费会员，无法使用重置卡"
        case "no_quota_used": return "当前额度尚未消耗，无需重置"
        case "card_expired": return "重置卡已过期"
        case "card_used": return "重置卡已使用"
        case "processing": return "正在处理上一笔重置请求，请稍候"
        default: return "当前不可使用重置卡"
        }
    }
}

public struct KimiQuotaResetUseResult: Sendable, Equatable {
    public var card: KimiQuotaResetCard
    public var quotaRefreshed: Bool

    public init(card: KimiQuotaResetCard, quotaRefreshed: Bool = false) {
        self.card = card
        self.quotaRefreshed = quotaRefreshed
    }
}

// MARK: - KimiUsageService

public struct KimiUsageService: Sendable {
    public typealias CredentialProvider = @Sendable (_ forceRefresh: Bool) async throws -> String

    private let auth: KimiAuthStore
    private let httpTransport: any KimiHTTPTransport
    private let credentialProvider: CredentialProvider?
    private let usageBaseURLOverride: URL?

    public init(
        auth: KimiAuthStore = .shared,
        httpTransport: any KimiHTTPTransport = URLSessionKimiHTTPTransport(),
        credentialProvider: CredentialProvider? = nil,
        usageBaseURLOverride: URL? = nil
    ) {
        self.auth = auth
        self.httpTransport = httpTransport
        self.credentialProvider = credentialProvider
        self.usageBaseURLOverride = usageBaseURLOverride
    }

    public init(
        session: URLSession,
        auth: KimiAuthStore = .shared,
        credentialProvider: CredentialProvider? = nil,
        usageBaseURLOverride: URL? = nil
    ) {
        self.init(
            auth: auth,
            httpTransport: URLSessionKimiHTTPTransport(session: session),
            credentialProvider: credentialProvider,
            usageBaseURLOverride: usageBaseURLOverride
        )
    }

    // MARK: 数据源 1：直连 /coding/v1/usages

    public func fetchDirect(region: KimiRegion? = nil) async throws -> KimiUsageSnapshot {
        let targetRegion: KimiRegion
        if let region {
            targetRegion = region
        } else {
            targetRegion = await auth.currentRegion()
        }
        let base: String
        if let override = usageBaseURLOverride {
            base = Self.stripTrailingSlashes(override.absoluteString)
        } else {
            base = targetRegion.usageAPIOrigin
        }
        guard let url = URL(string: base + "/coding/v1/usages"), url.host != nil else {
            throw KimiUsageError.invalidResponse
        }

        let token = try await resolveAccessToken(forceRefresh: false)
        do {
            return try await performDirectRequest(url: url, token: token)
        } catch let error as KimiUsageError where error == .unauthorized {
            let refreshed = try await resolveAccessToken(forceRefresh: true)
            return try await performDirectRequest(url: url, token: refreshed)
        }
    }

    public func fetch(region: KimiRegion? = nil) async throws -> KimiUsageSnapshot {
        try await fetchDirect(region: region)
    }

    private func resolveAccessToken(forceRefresh: Bool) async throws -> String {
        do {
            if let credentialProvider {
                return try await credentialProvider(forceRefresh)
            }
            return try await auth.accessToken(forceRefresh: forceRefresh)
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            if let usageError = error as? KimiUsageError { throw usageError }
            if let authError = error as? KimiAuthError, authError == .notLoggedIn {
                throw KimiUsageError.notLoggedIn
            }
            throw KimiUsageError.unauthorized
        }
    }

    private func performDirectRequest(url: URL, token: String) async throws -> KimiUsageSnapshot {
        let request = KimiHTTPRequest(
            url: url,
            method: "GET",
            headers: [
                "Authorization": "Bearer \(token)",
                "Accept": "application/json",
                "User-Agent": "Feral/0.1.0",
            ],
            timeout: 30
        )
        let response: KimiHTTPResponse
        do {
            response = try await httpTransport.perform(request)
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            if let usageError = error as? KimiUsageError { throw usageError }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            throw KimiUsageError.transport(message.isEmpty ? "网络请求失败" : message)
        }

        switch response.statusCode {
        case 200:
            break
        case 401:
            throw KimiUsageError.unauthorized
        case 403:
            let text = String(decoding: response.body, as: UTF8.self)
            if text.contains("access_terminated_error") {
                throw KimiUsageError.frozen
            }
            throw KimiUsageError.unauthorized
        case 404:
            throw KimiUsageError.unsupported
        default:
            throw KimiUsageError.http(response.statusCode)
        }

        guard let value = try? JSONDecoder().decode(JSONValue.self, from: response.body),
              value.objectValue != nil
        else {
            throw KimiUsageError.invalidResponse
        }
        return Self.parseDirectUsageJSON(value)
    }

    // MARK: 数据源 2：经电脑 KAP /oauth/usage

    public func fetchKAP(
        kapClient: any KimiKAPUsageProviding,
        provider: String? = nil
    ) async throws -> KimiUsageSnapshot {
        do {
            let json = try await kapClient.fetchKAPUsageJSON(provider: provider)
            return try Self.parseKAPUsageJSON(json)
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            if let usageError = error as? KimiUsageError { throw usageError }
            if let kimiError = error as? KimiError {
                if kimiError.kind == .authExpired || (kimiError.httpStatus == 401 && kimiError.kind != .modelAuthError) {
                    throw KimiUsageError.unauthorized
                }
                throw kimiError
            }
            if let authError = error as? KimiAuthError {
                switch authError {
                case .notLoggedIn: throw KimiUsageError.notLoggedIn
                case .unauthorized: throw KimiUsageError.unauthorized
                default: throw KimiUsageError.transport(error.localizedDescription)
                }
            }
            throw KimiUsageError.transport(error.localizedDescription)
        }
    }

    public func fetchKAP(
        using client: KimiRESTClient,
        provider: String? = nil
    ) async throws -> KimiUsageSnapshot {
        try await fetchKAP(kapClient: client, provider: provider)
    }

    public func fetchKAP(
        using httpClient: KimiHTTPClient,
        provider: String? = nil
    ) async throws -> KimiUsageSnapshot {
        try await fetchKAP(kapClient: httpClient, provider: provider)
    }

    public func fetchPreferred(
        kapClient: (any KimiKAPUsageProviding)? = nil,
        provider: String? = nil
    ) async throws -> KimiUsageSnapshot {
        let region = await auth.currentRegion()
        return try await fetchPreferred(kapClient: kapClient, provider: provider, region: region)
    }

    public func fetchPreferred(
        kapClient: (any KimiKAPUsageProviding)? = nil,
        provider: String? = nil,
        region: KimiRegion
    ) async throws -> KimiUsageSnapshot {
        guard let kapClient else {
            return try await fetchDirect(region: region)
        }
        do {
            return try await fetchKAP(kapClient: kapClient, provider: provider)
        } catch {
            let firstError = error
            if Self.isCancellation(firstError) { throw CancellationError() }
            if Self.isAuthLoginError(firstError) { throw firstError }

            do {
                return try await fetchDirect(region: region)
            } catch {
                let fallbackError = error
                if Self.isCancellation(fallbackError) { throw CancellationError() }
                if let usageError = fallbackError as? KimiUsageError,
                   usageError == .notLoggedIn || usageError == .unauthorized {
                    throw usageError
                }
                throw firstError
            }
        }
    }

    // MARK: - 配额重置卡（2.11+ canUseQuotaResetCards 门）

    // KimiHTTPClient + 显式 gates：主签名 gates 紧随 kap 之后。

    public func listQuotaResetCards(
        kap: KimiHTTPClient,
        gates: KimiGates,
        pageSize: Int = 50,
        pageToken: String? = nil,
        language: String = "zh"
    ) async throws -> KimiQuotaResetCardsPage {
        try requireResetCardsGate(gates.canUseQuotaResetCards)
        let client = Self.restClient(for: kap, gates: gates)
        return try await listQuotaResetCards(
            client: client,
            pageSize: pageSize,
            pageToken: pageToken,
            language: language
        )
    }

    // 兼容 pageSize/pageToken/language 在前、gates 在后的调用顺序（pageSize 非默认消除重载歧义）。
    public func listQuotaResetCards(
        kap: KimiHTTPClient,
        pageSize: Int,
        pageToken: String? = nil,
        language: String = "zh",
        gates: KimiGates
    ) async throws -> KimiQuotaResetCardsPage {
        try await listQuotaResetCards(
            kap: kap,
            gates: gates,
            pageSize: pageSize,
            pageToken: pageToken,
            language: language
        )
    }

    public func quotaCardEligibility(
        kap: KimiHTTPClient,
        cardID: String,
        gates: KimiGates,
        language: String = "zh"
    ) async throws -> KimiQuotaCardEligibility {
        try requireResetCardsGate(gates.canUseQuotaResetCards)
        let client = Self.restClient(for: kap, gates: gates)
        return try await quotaCardEligibility(client: client, cardID: cardID, language: language)
    }

    public func quotaCardEligibility(
        kap: KimiHTTPClient,
        cardID: String,
        language: String,
        gates: KimiGates
    ) async throws -> KimiQuotaCardEligibility {
        try await quotaCardEligibility(
            kap: kap,
            cardID: cardID,
            gates: gates,
            language: language
        )
    }

    public func useQuotaResetCard(
        kap: KimiHTTPClient,
        cardID: String,
        gates: KimiGates,
        language: String = "zh"
    ) async throws -> KimiQuotaResetUseResult {
        try requireResetCardsGate(gates.canUseQuotaResetCards)
        let client = Self.restClient(for: kap, gates: gates)
        return try await useQuotaResetCard(client: client, cardID: cardID, language: language)
    }

    public func useQuotaResetCard(
        kap: KimiHTTPClient,
        cardID: String,
        language: String,
        gates: KimiGates
    ) async throws -> KimiQuotaResetUseResult {
        try await useQuotaResetCard(
            kap: kap,
            cardID: cardID,
            gates: gates,
            language: language
        )
    }

    // KimiRESTClient：直接使用 client.gates 与 K4 已封装的三个方法。

    public func listQuotaResetCards(
        client: KimiRESTClient,
        pageSize: Int = 50,
        pageToken: String? = nil,
        language: String = "zh"
    ) async throws -> KimiQuotaResetCardsPage {
        try requireResetCardsGate(await client.gates.canUseQuotaResetCards)
        let raw = try await client.quotaResetCards(
            pageSize: pageSize,
            pageToken: pageToken,
            language: language
        )
        return try Self.parseResetCardsPage(raw)
    }

    public func listQuotaResetCards(
        using client: KimiRESTClient,
        pageSize: Int = 50,
        pageToken: String? = nil,
        language: String = "zh"
    ) async throws -> KimiQuotaResetCardsPage {
        try await listQuotaResetCards(
            client: client,
            pageSize: pageSize,
            pageToken: pageToken,
            language: language
        )
    }

    public func quotaCardEligibility(
        client: KimiRESTClient,
        cardID: String,
        language: String = "zh"
    ) async throws -> KimiQuotaCardEligibility {
        try requireResetCardsGate(await client.gates.canUseQuotaResetCards)
        let raw = try await client.quotaResetCardEligibility(cardID: cardID, language: language)
        return try Self.parseResetCardEligibility(raw)
    }

    public func quotaCardEligibility(
        using client: KimiRESTClient,
        cardID: String,
        language: String = "zh"
    ) async throws -> KimiQuotaCardEligibility {
        try await quotaCardEligibility(client: client, cardID: cardID, language: language)
    }

    public func useQuotaResetCard(
        client: KimiRESTClient,
        cardID: String,
        language: String = "zh"
    ) async throws -> KimiQuotaResetUseResult {
        try requireResetCardsGate(await client.gates.canUseQuotaResetCards)
        let raw = try await client.useQuotaResetCard(cardID: cardID, language: language)
        return try Self.parseResetUseResult(raw)
    }

    public func useQuotaResetCard(
        using client: KimiRESTClient,
        cardID: String,
        language: String = "zh"
    ) async throws -> KimiQuotaResetUseResult {
        try await useQuotaResetCard(client: client, cardID: cardID, language: language)
    }

    // MARK: - 直连解析（JSONValue 容错）

    private static func parseDirectUsageJSON(_ rootValue: JSONValue) -> KimiUsageSnapshot {
        let root = rootValue.objectValue ?? [:]
        let usages = root["usages"]?.objectValue

        let new5h = firstRatioWindow(
            in: usages,
            entryKeys: ["limit_5h", "limit5h"],
            ratioKeys: ["used_ratio", "usedRatio"],
            resetKeys: ["reset_time", "resetTime", "resetAt"]
        )
        let new7d = firstRatioWindow(
            in: usages,
            entryKeys: ["limit_7d", "limit7d"],
            ratioKeys: ["used_ratio", "usedRatio"],
            resetKeys: ["reset_time", "resetTime", "resetAt"]
        )
        let newMonthTotal = firstRatioWindow(
            in: usages,
            entryKeys: ["limit_month_total", "monthTotal"],
            ratioKeys: ["used_ratio", "usedRatio"],
            resetKeys: ["reset_time", "resetTime", "resetAt"]
        )
        let newMonthCode = firstRatioWindow(
            in: usages,
            entryKeys: ["limit_month_code", "monthCode"],
            ratioKeys: ["used_ratio", "usedRatio"],
            resetKeys: ["reset_time", "resetTime", "resetAt"]
        )

        let legacyWeekly = root["usage"]?.objectValue.flatMap(legacyWindow)
        let legacyFiveHour = legacyFiveHourWindow(from: root["limits"]?.arrayValue)

        var windows: [KimiUsageWindow] = []
        appendWindow(&windows, slot: new5h ?? legacyFiveHour, id: "5h", title: "5 小时额度")
        appendWindow(&windows, slot: new7d ?? legacyWeekly, id: "7d", title: "7 天额度")
        appendWindow(&windows, slot: newMonthTotal, id: "monthTotal", title: "月度总额度")
        appendWindow(&windows, slot: newMonthCode, id: "monthCode", title: "月度 Code 额度")

        var extra: KimiExtraUsage? = nil
        for key in ["boosterWallet", "booster_wallet", "extraUsage", "extra_usage"] {
            guard let candidate = root[key], candidate != .null else { continue }
            if let parsed = parseExtraUsage(candidate) {
                extra = parsed
                break
            }
        }

        return KimiUsageSnapshot(
            windows: windows,
            extraUsage: extra,
            sourceDescription: "直连读取"
        )
    }

    private static func parseKAPUsageJSON(_ raw: JSONValue) throws -> KimiUsageSnapshot {
        guard var root = raw.objectValue else { throw KimiUsageError.invalidResponse }

        // 兼容调用方直接传外层 `{code:0, data:{...}}` 信封。
        if root["kind"] == nil, let code = root["code"], code != .null,
           let nestedData = root["data"]?.objectValue {
            root = nestedData
        }

        let kind = root["kind"]?.stringValue
        if kind == "error" {
            let status = intValue(root["status"]) ?? intValue(root["statusCode"])
            let rawMessage = root["message"]?.stringValue ?? root["msg"]?.stringValue ?? ""
            let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if status == 401 || status == 403 { throw KimiUsageError.unauthorized }
            if status == 404 { throw KimiUsageError.unsupported }
            if !message.isEmpty { throw KimiUsageError.transport(message) }
            if let status { throw KimiUsageError.http(status) }
            throw KimiUsageError.transport("服务端返回未知错误")
        }

        let quota = root["quota"]?.objectValue ?? root
        guard let usages = quota["usages"]?.objectValue else {
            throw KimiUsageError.invalidResponse
        }

        var windows: [KimiUsageWindow] = []
        appendWindow(
            &windows,
            slot: firstRatioWindow(
                in: usages,
                entryKeys: ["limit5h", "limit_5h"],
                ratioKeys: ["usedRatio", "used_ratio"],
                resetKeys: ["resetAt", "resetTime", "reset_time"]
            ),
            id: "5h",
            title: "5 小时额度"
        )
        appendWindow(
            &windows,
            slot: firstRatioWindow(
                in: usages,
                entryKeys: ["limit7d", "limit_7d"],
                ratioKeys: ["usedRatio", "used_ratio"],
                resetKeys: ["resetAt", "resetTime", "reset_time"]
            ),
            id: "7d",
            title: "7 天额度"
        )
        appendWindow(
            &windows,
            slot: firstRatioWindow(
                in: usages,
                entryKeys: ["monthTotal", "limit_month_total"],
                ratioKeys: ["usedRatio", "used_ratio"],
                resetKeys: ["resetAt", "resetTime", "reset_time"]
            ),
            id: "monthTotal",
            title: "月度总额度"
        )
        appendWindow(
            &windows,
            slot: firstRatioWindow(
                in: usages,
                entryKeys: ["monthCode", "limit_month_code"],
                ratioKeys: ["usedRatio", "used_ratio"],
                resetKeys: ["resetAt", "resetTime", "reset_time"]
            ),
            id: "monthCode",
            title: "月度 Code 额度"
        )

        let extraValue = quota["extraUsage"]
        let extra: KimiExtraUsage?
        if let extraValue, extraValue != .null {
            extra = parseExtraUsage(extraValue)
        } else {
            extra = nil
        }

        return KimiUsageSnapshot(
            windows: windows,
            extraUsage: extra,
            sourceDescription: "经电脑读取"
        )
    }

    private typealias ParsedRatioWindow = (fraction: Double, resetsAt: Date?)

    private static func appendWindow(
        _ windows: inout [KimiUsageWindow],
        slot: ParsedRatioWindow?,
        id: String,
        title: String
    ) {
        guard let slot else { return }
        windows.append(KimiUsageWindow(
            id: id,
            title: title,
            usedFraction: slot.fraction,
            resetsAt: slot.resetsAt
        ))
    }

    private static func firstRatioWindow(
        in usages: [String: JSONValue]?,
        entryKeys: [String],
        ratioKeys: [String],
        resetKeys: [String]
    ) -> ParsedRatioWindow? {
        guard let usages else { return nil }
        for key in entryKeys {
            guard let entry = usages[key]?.objectValue else { continue }
            if let window = ratioWindow(entry, ratioKeys: ratioKeys, resetKeys: resetKeys) {
                return window
            }
        }
        return nil
    }

    private static func ratioWindow(
        _ entry: [String: JSONValue],
        ratioKeys: [String],
        resetKeys: [String]
    ) -> ParsedRatioWindow? {
        var ratio: Double? = nil
        for key in ratioKeys {
            if let value = doubleValue(entry[key]) {
                ratio = value
                break
            }
        }
        guard let ratio, ratio.isFinite else { return nil }
        return (ratio, dateValue(firstValue(in: entry, keys: resetKeys)))
    }

    private static func legacyFiveHourWindow(from limits: [JSONValue]?) -> ParsedRatioWindow? {
        guard let limits else { return nil }
        // 对齐 Feral：取第一个匹配 5 小时窗口的元素，再读其 detail。
        for item in limits {
            guard let dict = item.objectValue,
                  let window = dict["window"]?.objectValue,
                  intValue(window["duration"]) == 300,
                  (window["timeUnit"]?.stringValue?.uppercased().contains("MINUTE") ?? false)
            else { continue }
            guard let detail = dict["detail"]?.objectValue else { return nil }
            return legacyWindow(detail)
        }
        return nil
    }

    private static func legacyWindow(_ dict: [String: JSONValue]) -> ParsedRatioWindow? {
        guard let limit = intValue(dict["limit"]), limit > 0 else { return nil }
        let fraction: Double
        if let used = intValue(dict["used"]) {
            fraction = Double(used) / Double(limit)
        } else if let remaining = intValue(dict["remaining"]) {
            fraction = Double(limit - remaining) / Double(limit)
        } else {
            return nil
        }
        let resetRaw = firstValue(in: dict, keys: ["resetTime", "reset_time", "resetAt"])
        return (fraction, dateValue(resetRaw))
    }

    private static func parseExtraUsage(_ value: JSONValue) -> KimiExtraUsage? {
        guard let dict = value.objectValue else { return nil }

        // 1) 扁平 cents 字段（camelCase / snake_case 均可）。
        if let balanceCents = firstInt(dict, keys: ["balanceCents", "balance_cents"]) {
            let currency = nonBlankString(firstString(dict, keys: ["currency"])) ?? "CNY"
            return KimiExtraUsage(
                balanceCents: balanceCents,
                totalCents: firstInt(dict, keys: ["totalCents", "total_cents"]),
                monthlyChargeLimitEnabled: firstBool(dict, keys: ["monthlyChargeLimitEnabled", "monthly_charge_limit_enabled"]),
                monthlyChargeLimitCents: firstInt(dict, keys: ["monthlyChargeLimitCents", "monthly_charge_limit_cents"]),
                monthlyUsedCents: firstInt(dict, keys: ["monthlyUsedCents", "monthly_used_cents"]),
                currency: currency
            )
        }

        // 2) 官方 CLI `/coding/v1/usages` 的真实 boosterWallet 嵌套固定点结构（1e6 单位 = 1 分）。
        guard let balance = dict["balance"]?.objectValue else { return nil }
        if let type = balance["type"]?.stringValue, type != "BOOSTER" { return nil }
        guard let amount = doubleValue(balance["amount"]), amount.isFinite, amount > 0 else {
            return nil
        }
        let totalCents = fixedPointToCents(amount)
        let balanceCents = doubleValue(balance["amountLeft"]).map(fixedPointToCents) ?? 0

        let monthlyLimitDict = (dict["monthlyChargeLimit"] ?? dict["monthly_charge_limit"])?.objectValue
        let monthlyUsedDict = (dict["monthlyUsed"] ?? dict["monthly_used"])?.objectValue
        let limitCents = monthlyLimitDict.flatMap { firstInt($0, keys: ["priceInCents", "price_in_cents"]) }
        let usedCents = monthlyUsedDict.flatMap { firstInt($0, keys: ["priceInCents", "price_in_cents"]) }

        let currency = nonBlankString(monthlyLimitDict.flatMap { firstString($0, keys: ["currency"]) })
            ?? nonBlankString(monthlyUsedDict.flatMap { firstString($0, keys: ["currency"]) })
            ?? nonBlankString(firstString(dict, keys: ["currency"]))
            ?? "CNY"

        return KimiExtraUsage(
            balanceCents: balanceCents,
            totalCents: totalCents,
            monthlyChargeLimitEnabled: firstBool(dict, keys: ["monthlyChargeLimitEnabled", "monthly_charge_limit_enabled"]) ?? false,
            monthlyChargeLimitCents: limitCents ?? 0,
            monthlyUsedCents: usedCents ?? 0,
            currency: currency
        )
    }

    private static func fixedPointToCents(_ value: Double) -> Int {
        let cents = value / 1_000_000
        if cents > 0, cents < 1 { return 1 }
        let rounded = cents.rounded()
        guard rounded.isFinite, rounded >= Double(Int.min), rounded <= Double(Int.max) else { return 0 }
        return Int(rounded)
    }

    // MARK: - 重置卡 JSONValue 解析与 K4 桥接

    private func requireResetCardsGate(_ allowed: Bool) throws {
        guard allowed else {
            throw KimiError(
                code: nil,
                message: "当前 Kimi Code 版本不支持此操作，请升级到 2.11.0（配额重置卡）。",
                httpStatus: 0,
                kind: .unsupportedCapability
            )
        }
    }

    private static func restClient(for kap: KimiHTTPClient, gates: KimiGates) -> KimiRESTClient {
        let meta = KimiMeta(
            product: "kimi-code-cli",
            serverVersion: gates.serverVersion?.description ?? "2.11.0",
            kimiAgentProtocolVersion: "1.0.0",
            capabilities: gates.capabilities,
            experimentalFlags: gates.experimentalFlags
        )
        return KimiRESTClient(http: kap, initialMeta: meta)
    }

    private static func unwrapResetData(_ raw: JSONValue) -> JSONValue {
        if raw["kind"]?.stringValue == nil, raw["code"] != nil, let nested = raw["data"], nested != .null {
            return nested
        }
        return raw
    }

    private static func validatedResetData(_ raw: JSONValue) throws -> [String: JSONValue] {
        let data = unwrapResetData(raw)
        guard let object = data.objectValue else {
            throw resetInvalidError("配额重置卡响应格式无效。")
        }
        if object["kind"]?.stringValue == "error" {
            let rawMessage = object["message"]?.stringValue ?? object["msg"]?.stringValue ?? ""
            let message = nonBlankString(rawMessage) ?? "配额重置卡请求失败，请稍后重试。"
            let status = intValue(object["status"]) ?? 0
            var dataJSON: String? = nil
            if JSONSerialization.isValidJSONObject(data.toAny()),
               let bytes = try? JSONSerialization.data(withJSONObject: data.toAny(), options: [.sortedKeys]) {
                dataJSON = String(data: bytes, encoding: .utf8)
            }
            throw KimiError(
                code: nil,
                message: message,
                httpStatus: status,
                dataJSON: dataJSON,
                kind: .other
            )
        }
        return object
    }

    private static func parseResetCardsPage(_ raw: JSONValue) throws -> KimiQuotaResetCardsPage {
        let object = try validatedResetData(raw)
        let kind = object["kind"]?.stringValue
        let availableRaw = object["available_cards"] ?? object["availableCards"]
        let historyRaw = object["history_cards"] ?? object["historyCards"]
        if kind != "ok", availableRaw == nil, historyRaw == nil {
            throw resetInvalidError("配额重置卡列表响应缺少卡片列表。")
        }
        let available = (availableRaw?.arrayValue ?? [])
            .compactMap(parseResetCard)
        let history = (historyRaw?.arrayValue ?? [])
            .compactMap(parseResetCard)
        let nextToken = nonBlankString(object["next_page_token"]?.stringValue)
            ?? nonBlankString(object["nextPageToken"]?.stringValue)
        return KimiQuotaResetCardsPage(
            availableCards: available,
            historyCards: history,
            nextPageToken: nextToken
        )
    }

    private static func parseResetCardEligibility(_ raw: JSONValue) throws -> KimiQuotaCardEligibility {
        let object = try validatedResetData(raw)
        guard let usable = boolValue(object["usable"]) else {
            throw resetInvalidError("配额重置卡资格响应缺少 usable 字段。")
        }
        let rawReason = nonBlankString(object["reason"]?.stringValue)
        let knownReasons: Set<String> = [
            "none", "not_paid_member", "no_quota_used", "card_expired",
            "card_used", "processing", "unspecified",
        ]
        let reason: String
        if let rawReason, knownReasons.contains(rawReason) {
            reason = rawReason
        } else {
            reason = usable ? "none" : "unspecified"
        }
        return KimiQuotaCardEligibility(
            usable: usable,
            reason: reason,
            isLegacyPlan: boolValue(object["is_legacy_plan"]) ?? boolValue(object["isLegacyPlan"]) ?? false,
            resetCode5h: boolValue(object["reset_code_5h"]) ?? boolValue(object["resetCode5h"]) ?? false,
            resetCode7d: boolValue(object["reset_code_7d"]) ?? boolValue(object["resetCode7d"]) ?? false
        )
    }

    private static func parseResetUseResult(_ raw: JSONValue) throws -> KimiQuotaResetUseResult {
        let object = try validatedResetData(raw)
        guard let cardJSON = object["card"], let card = parseResetCard(cardJSON) else {
            throw resetInvalidError("配额重置卡使用结果缺少有效 card。")
        }
        let refreshed = boolValue(object["quota_refreshed"]) ?? boolValue(object["quotaRefreshed"]) ?? false
        return KimiQuotaResetUseResult(card: card, quotaRefreshed: refreshed)
    }

    private static func parseResetCard(_ value: JSONValue) -> KimiQuotaResetCard? {
        guard let object = value.objectValue,
              let id = nonBlankString(object["id"]?.stringValue)
        else { return nil }
        let cardName = object["card_name"]?.stringValue
            ?? object["cardName"]?.stringValue
            ?? ""
        let status = nonBlankString(object["status"]?.stringValue) ?? "available"
        let expiredAt = dateValue(object["expired_at"]) ?? dateValue(object["expiredAt"])
        let usedAt = dateValue(object["used_at"]) ?? dateValue(object["usedAt"])
        return KimiQuotaResetCard(
            id: id,
            cardName: cardName,
            status: status,
            expiredAt: expiredAt,
            usedAt: usedAt
        )
    }

    private static func resetInvalidError(_ message: String) -> KimiError {
        KimiError(code: nil, message: message, httpStatus: 0, kind: .invalidResponse)
    }

    // MARK: - 基础 JSON / 通用辅助

    private static func firstValue(in dict: [String: JSONValue], keys: [String]) -> JSONValue? {
        for key in keys {
            if let value = dict[key] { return value }
        }
        return nil
    }

    private static func firstInt(_ dict: [String: JSONValue], keys: [String]) -> Int? {
        for key in keys {
            if let value = intValue(dict[key]) { return value }
        }
        return nil
    }

    private static func firstBool(_ dict: [String: JSONValue], keys: [String]) -> Bool? {
        for key in keys {
            if let value = boolValue(dict[key]) { return value }
        }
        return nil
    }

    private static func firstString(_ dict: [String: JSONValue], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key]?.stringValue { return value }
        }
        return nil
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        switch value {
        case let .number(number):
            guard number.isFinite, number >= Double(Int.min), number <= Double(Int.max) else { return nil }
            return Int(number)
        case let .string(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int(trimmed) { return int }
            if let double = Double(trimmed), double.isFinite,
               double >= Double(Int.min), double <= Double(Int.max) {
                return Int(double)
            }
            return nil
        default:
            return nil
        }
    }

    private static func doubleValue(_ value: JSONValue?) -> Double? {
        guard let value else { return nil }
        switch value {
        case let .number(number):
            return number.isFinite ? number : nil
        case let .string(raw):
            guard let number = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  number.isFinite else { return nil }
            return number
        default:
            return nil
        }
    }

    private static func boolValue(_ value: JSONValue?) -> Bool? {
        guard let value else { return nil }
        switch value {
        case let .bool(bool):
            return bool
        case let .string(raw):
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    private static func dateValue(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        switch value {
        case let .string(raw):
            return KimiDate.parse(raw)
        case let .number(number):
            guard number.isFinite, number > 0 else { return nil }
            let seconds = number > 100_000_000_000 ? number / 1_000 : number
            return Date(timeIntervalSince1970: seconds)
        default:
            return nil
        }
    }

    private static func nonBlankString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripTrailingSlashes(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if let authError = error as? KimiAuthError, authError == .cancelled { return true }
        return false
    }

    private static func isAuthLoginError(_ error: any Error) -> Bool {
        if let usageError = error as? KimiUsageError {
            return usageError == .unauthorized || usageError == .notLoggedIn
        }
        if let authError = error as? KimiAuthError {
            return authError == .unauthorized || authError == .notLoggedIn
        }
        if let kimiError = error as? KimiError {
            return kimiError.kind == .authExpired
                || (kimiError.httpStatus == 401 && kimiError.kind != .modelAuthError)
        }
        return false
    }
}
