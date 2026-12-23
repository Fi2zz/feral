import Foundation
import KimiKit

struct OCProbeResult {
    var address: String
    var ok: Bool
    var detail: String
    var rttMS: TimeInterval?
}

nonisolated enum RemoteDiagnosticsRunner {
    static func ocResults(
        server: RemoteServer, api: any RemoteAPI
    ) async -> [OCProbeResult] {
        let addresses = server.candidateURLs
        let values = await withTaskGroup(of: (Int, OCProbeResult).self) { group in
            for (index, address) in addresses.enumerated() {
                group.addTask {
                    let start = Date()
                    do {
                        let info = try await api.info(server: server, url: address)
                        let ms = Date().timeIntervalSince(start) * 1000
                        return (index, OCProbeResult(
                            address: address, ok: true,
                            detail: "OpenCode \(info.version)", rttMS: ms
                        ))
                    } catch {
                        let summary = OCProbeClassifier.summary(error: error, address: address)
                        return (index, OCProbeResult(
                            address: address, ok: false,
                            detail: summary.message, rttMS: nil
                        ))
                    }
                }
            }
            var collected: [(Int, OCProbeResult)] = []
            for await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }
        }
        return values.map(\.1)
    }

    @MainActor
    static func kimiInputs(
        store: RemoteMonitorStore
    ) async -> (
        meta: Result<KimiMeta, any Error>,
        rttMS: TimeInterval?,
        devices: Result<KimiDeviceList, any Error>,
        live: KimiLiveStatus,
        authStatus: Result<KimiAuthServerStatus, any Error>?
    ) {
        let api = store.diagnosticsAPI
        let bridge = api as? KimiBridgeClient
        let metaTask: Task<(Result<KimiMeta, any Error>, TimeInterval?), Never> = Task {
            if let bridge {
                let start = Date()
                let result = await bridge.fetchMetaResult()
                let rtt: TimeInterval? = {
                    if case .success = result { return Date().timeIntervalSince(start) * 1_000 }
                    return nil
                }()
                return (result, rtt)
            }
            return await timedMeta {
                try await api.info(server: store.server, url: store.server.url)
            }
        }
        let deviceTask: Task<Result<KimiDeviceList, any Error>, Never> = Task {
            do { return .success(try await KimiDeviceClient().devices()) }
            catch { return .failure(error) }
        }
        let authTask: Task<Result<KimiAuthServerStatus, any Error>?, Never>? = bridge.map { bridge in
            Task { await bridge.authStatusResult() }
        }
        let live = await store.kimiLiveStatusSnapshot()
            ?? KimiLiveStatus(
                openRequested: false, lastFrameAt: nil,
                subscriptionPending: false, subscriptionAcknowledged: false,
                lastError: nil
            )
        let (meta, rtt) = await metaTask.value
        let devices = await deviceTask.value
        let authStatus = await authTask?.value
        return (meta, rtt, devices, live, authStatus)
    }

    private static func timedMeta(
        _ operation: @escaping () async throws -> RemoteServerInfo
    ) async -> (Result<KimiMeta, any Error>, TimeInterval?) {
        let start = Date()
        do {
            let info = try await withTimeout(operation)
            let meta = KimiMeta(
                product: info.product, serverVersion: info.version,
                kimiAgentProtocolVersion: info.kapVersion,
                capabilities: info.capabilities
            )
            return (.success(meta), Date().timeIntervalSince(start) * 1000)
        } catch { return (.failure(error), nil) }
    }

    private static func withTimeout<T>(
        _ operation: @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw RemoteError("诊断超时", urlErrorCode: URLError.Code.timedOut.rawValue)
            }
            guard let value = try await group.next() else {
                throw RemoteError("诊断超时", urlErrorCode: URLError.Code.timedOut.rawValue)
            }
            group.cancelAll()
            return value
        }
    }
}
