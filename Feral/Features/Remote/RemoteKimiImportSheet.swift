import FeralSharedCore
import KimiKit
import SwiftUI

/// 导入电脑终端里被 visibility 隐藏的其它会话（2.10+）。
struct RemoteKimiImportSheet: View {
    let store: RemoteMonitorStore
    let onImported: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<String> = []
    @State private var importing = false
    @State private var didRequestLoad = false

    private var sessions: [KimiSession] {
        store.importableSessions
    }

    private var grouped: [(directory: String, items: [KimiSession])] {
        var order: [String] = []
        var buckets: [String: [KimiSession]] = [:]
        for session in sessions {
            let key = session.directory.isEmpty ? "其它目录" : session.directory
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(session)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.importableSessionsLoading && sessions.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取可导入会话…").foregroundStyle(.secondary)
                    }
                } else if let error = store.importableSessionsError, sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.callout).foregroundStyle(.red)
                        Button("重试") {
                            _Concurrency.Task { await store.loadImportableSessions() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                } else if sessions.isEmpty {
                    Text("没有需要导入的隐藏会话")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(grouped, id: \.directory) { group in
                        Section(group.directory) {
                            ForEach(group.items, id: \.id) { session in
                                row(session)
                            }
                        }
                    }
                }
            }
            .navigationTitle("导入终端会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !sessions.isEmpty {
                    HStack(spacing: 10) {
                        Button("全部导入") {
                            importSessions(ids: sessions.map(\.id))
                        }
                        .buttonStyle(.bordered)
                        .disabled(importing)
                        Spacer()
                        Button(selectedIDs.isEmpty ? "选择要导入的会话" : "导入 \(selectedIDs.count) 个") {
                            importSessions(ids: Array(selectedIDs))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedIDs.isEmpty || importing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                }
            }
            .task {
                guard !didRequestLoad else { return }
                didRequestLoad = true
                await store.loadImportableSessions()
            }
        }
    }

    private func row(_ session: KimiSession) -> some View {
        let selected = selectedIDs.contains(session.id)
        return Button {
            if selected {
                selectedIDs.remove(session.id)
            } else {
                selectedIDs.insert(session.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title.isEmpty ? session.id : session.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if !session.directory.isEmpty {
                            Text(session.directory)
                        }
                        if let updated = session.updatedAt {
                            Text(DateFormat.shortDateTimeText(updated))
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(importing)
    }

    private func importSessions(ids: [String]) {
        guard !ids.isEmpty, !importing else { return }
        importing = true
        _Concurrency.Task {
            let count = await store.importSessions(ids: ids)
            await MainActor.run {
                importing = false
                if count > 0 {
                    onImported(count)
                    dismiss()
                }
            }
        }
    }
}
