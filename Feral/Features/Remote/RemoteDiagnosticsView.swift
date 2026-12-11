import SwiftUI

/// 逐个候选地址做一次 `/api/info` 探测，帮助判断是地址、网络还是 server 的问题。
struct RemoteDiagnosticsView: View {
    let server: RemoteServer
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [Report] = []
    @State private var running = false

    struct Report: Identifiable {
        let id = UUID()
        var address: String
        var ok: Bool
        var detail: String
    }

    var body: some View {
        NavigationStack {
            List {
                Section("电脑") {
                    Text(server.displayName)
                    Text(server.url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("地址探测") {
                    if running && reports.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("正在探测…") }
                    }
                    ForEach(reports) { report in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: report.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(report.ok ? .green : .red)
                                Text(report.address)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                            }
                            Text(report.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("连接诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重新探测") {
                        _Concurrency.Task { await probe() }
                    }
                    .disabled(running)
                }
            }
            .task { await probe() }
        }
    }

    private func probe() async {
        running = true
        reports = []
        let client = RemoteAPIFactory.make(for: server)
        for address in server.candidateURLs {
            do {
                let info = try await client.info(server: server, url: address)
                let name = server.provider == .kimiCode ? "Kimi Code" : "OpenCode"
                var detail = "\(name) \(info.version)"
                if let pid = info.pid { detail += " · pid \(pid)" }
                if let kap = info.kapVersion { detail += " · KAP \(kap)" }
                reports.append(Report(address: address, ok: true, detail: detail))
            } catch {
                let name = server.provider == .kimiCode ? "Kimi Code" : "OpenCode"
                reports.append(Report(
                    address: address, ok: false,
                    detail: "\(name)：\((error as? RemoteError)?.message ?? error.localizedDescription)"
                ))
            }
        }
        running = false
    }
}
