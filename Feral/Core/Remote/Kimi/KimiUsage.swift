import Foundation
import KimiKit

/// Feral 现有订阅用量 UI（`KimiUsageSection`）使用的三窗口模型；内部数据源切到包内 `KimiUsageService`。
nonisolated struct KimiCodeUsage: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let usedFraction: Double
        let resetsAt: Date?

        init(usedFraction: Double, resetsAt: Date? = nil) {
            self.usedFraction = usedFraction
            self.resetsAt = resetsAt
        }

        var clampedFraction: Double { min(max(usedFraction, 0), 1) }
    }

    let fiveHour: Window?
    let weekly: Window?
    let monthTotal: Window?
    let monthCode: Window?

    init(
        fiveHour: Window?,
        weekly: Window?,
        monthTotal: Window?,
        monthCode: Window? = nil
    ) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.monthTotal = monthTotal
        self.monthCode = monthCode
    }

    init(snapshot: KimiKit.KimiUsageSnapshot) {
        func mapped(_ window: KimiUsageWindow?) -> Window? {
            window.map { Window(usedFraction: $0.usedFraction, resetsAt: $0.resetsAt) }
        }
        self.init(
            fiveHour: mapped(snapshot.fiveHour),
            weekly: mapped(snapshot.weekly),
            monthTotal: mapped(snapshot.monthTotal),
            monthCode: mapped(snapshot.monthCode)
        )
    }
}

/// 轻量桥接：委托 K7 `KimiUsageService.fetchDirect`（自动支持 `.com` / `.ai` region 与 401 刷新一次重试）。
nonisolated struct KimiUsageClient: Sendable {
    typealias CredentialProvider = @Sendable (_ forceRefresh: Bool) async throws -> String

    static let endpoint = URL(string: "https://api.kimi.com/coding/v1/usages")!

    var session: URLSession
    var region: KimiRegion?
    private let credential: CredentialProvider?
    private let auth: KimiAuthStore
    private let usageBaseURLOverride: URL?

    init(
        session: URLSession = .shared,
        credential: CredentialProvider? = nil,
        region: KimiRegion? = nil,
        usageBaseURLOverride: URL? = nil,
        auth: KimiAuthStore = .shared
    ) {
        self.session = session
        self.credential = credential
        self.region = region
        self.usageBaseURLOverride = usageBaseURLOverride
        self.auth = auth
    }

    func fetch() async throws -> KimiCodeUsage {
        KimiCodeUsage(snapshot: try await fetchSnapshot())
    }

    func fetch(token: String) async throws -> KimiCodeUsage {
        let service = KimiUsageService(
            session: session,
            auth: auth,
            credentialProvider: { _ in token },
            usageBaseURLOverride: usageBaseURLOverride
        )
        do {
            return KimiCodeUsage(snapshot: try await service.fetchDirect(region: region))
        } catch let usageError as KimiUsageError {
            throw usageError
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            throw KimiUsageError.mapped(from: error)
        }
    }

    /// 读取完整快照（含 monthCode / extraUsage / sourceDescription），region 可覆盖直连区服。
    func fetchSnapshot(region: KimiRegion? = nil) async throws -> KimiUsageSnapshot {
        let service = KimiUsageService(
            session: session,
            auth: auth,
            credentialProvider: credential,
            usageBaseURLOverride: usageBaseURLOverride
        )
        do {
            return try await service.fetchDirect(region: region ?? self.region)
        } catch let usageError as KimiUsageError {
            throw usageError
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            throw KimiUsageError.mapped(from: error)
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if let authError = error as? KimiAuthError, authError == .cancelled { return true }
        return false
    }
}
