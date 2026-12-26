import FeralSharedCore
import SwiftUI

struct RemoteDiagnosticsView: View {
    let store: RemoteMonitorStore
    var onRepair: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var generation = 0
    @State private var running = false
    @State private var ocReports: [OCReport] = []
    @State private var kimiLayers: [KimiLayerReport] = []
    @State private var rttSamples: [String: [TimeInterval]] = [:]

    struct OCReport: Identifiable {
        let address: String
        var id: String { address }
        var ok: Bool
        var detail: String
    }

    var body: some View {
        NavigationStack {
            List {
                Section("电脑") {
                    Text(store.server.displayName)
                    Text(store.server.url).font(.caption).foregroundStyle(.secondary)
                }
                if store.server.provider == .kimiCode { kimiSection } else { openCodeSection }
                timingSection
            }
            .navigationTitle("连接诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重新探测") { generation += 1 }
                        .disabled(running)
                }
            }
            .task(id: generation) { await probe() }
        }
    }

    private var timingSection: some View {
        Section("最近连接耗时") {
            if store.connectionTimings.isEmpty {
                Text("暂无记录").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(store.connectionTimings) { item in
                HStack(spacing: 8) {
                    Text(item.label).font(.callout)
                    Spacer(minLength: 4)
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text("\(item.milliseconds) ms").font(.callout.monospacedDigit())
                }
            }
        }
    }

    private var openCodeSection: some View {
        Section("地址探测") {
            if running && ocReports.isEmpty { Text("正在并发探测…") }
            ForEach(ocReports) { report in
                VStack(alignment: .leading, spacing: 4) {
                    Label(report.address, systemImage: report.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.caption.monospaced())
                        .foregroundStyle(report.ok ? .green : .red)
                    Text(report.detail).font(.caption2).foregroundStyle(.secondary)
                    if !report.ok, report.detail.contains("登录失效"), let onRepair {
                        Button("重新配对", action: onRepair).font(.caption)
                    }
                }
            }
        }
    }

    private var kimiSection: some View {
        Section("链路诊断") {
            if running && kimiLayers.isEmpty { Text("正在采集…") }
            ForEach(kimiLayers) { layer in
                VStack(alignment: .leading, spacing: 4) {
                    Label(layer.title, systemImage: icon(for: layer.kind))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(color(for: layer.kind))
                    Text(layer.detail).font(.caption2).foregroundStyle(.secondary)
                    if layer.needsRepair, let onRepair {
                        Button("去重新登录", action: onRepair).font(.caption)
                    }
                }
            }
        }
    }

    private func icon(for kind: KimiLayerKind) -> String {
        switch kind {
        case .ok: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .pending: "questionmark.circle"
        case .blocked: "arrow.turn.down.right.circle"
        }
    }

    private func color(for kind: KimiLayerKind) -> Color {
        switch kind {
        case .ok: .green
        case .failed: .red
        case .pending: .orange
        case .blocked: .secondary
        }
    }

    private func probe() async {
        running = true
        let current = generation
        if store.server.provider == .opencode {
            let results = await RemoteDiagnosticsRunner.ocResults(server: store.server, api: store.diagnosticsAPI)
            guard current == generation, !Task.isCancelled else { return }
            var nextSamples = rttSamples
            for result in results where result.ok {
                nextSamples = RemoteRTTHistory.recording(
                    result.rttMS, in: nextSamples, for: result.address
                )
            }
            rttSamples = nextSamples
            ocReports = results.map { result in
                var detail = result.detail
                if result.ok, let mean = RemoteRTTHistory.mean(nextSamples[result.address] ?? []) {
                    detail += String(format: " · 最近均值 %.0f ms", mean)
                }
                return OCReport(address: result.address, ok: result.ok, detail: detail)
            }
        } else {
            let inputs = await RemoteDiagnosticsRunner.kimiInputs(store: store)
            guard current == generation, !Task.isCancelled else { return }
            if let ms = inputs.rttMS {
                rttSamples = RemoteRTTHistory.recording(ms, in: rttSamples, for: "kimi-meta")
            }
            var layers = KimiLayerBuilder.build(
                metaResult: inputs.meta,
                rttSamples: rttSamples["kimi-meta"] ?? [],
                devicesResult: inputs.devices,
                deviceID: store.server.deviceID,
                live: inputs.live
            )
            if let authStatus = inputs.authStatus {
                layers.append(RemoteKimiDiagnosticsPresentation.modelAccountReport(authStatus))
            }
            kimiLayers = layers
        }
        running = false
    }
}
