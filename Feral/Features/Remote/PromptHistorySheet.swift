import FeralSharedCore
import SwiftUI

/// Prompt 历史面板：搜索 + 本会话/全部过滤，点选仅放入草稿（绝不自动发送）。
struct PromptHistorySheet: View {
    let store: RemoteMonitorStore
    let sessionID: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [PromptHistoryEntry] = []
    @State private var searchText = ""
    @State private var scope: Scope = .session
    @State private var loading = true

    private enum Scope: String, CaseIterable, Identifiable {
        case session = "本会话"
        case all = "全部会话"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("范围", selection: $scope) {
                    ForEach(Scope.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .onChange(of: scope) { _, _ in
                    _Concurrency.Task { await load() }
                }
                if loading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取历史输入…").foregroundStyle(.secondary)
                    }
                } else if entries.isEmpty {
                    Text("没有匹配的历史输入")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            onPick(entry.text)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.text)
                                    .font(.callout)
                                    .lineLimit(3)
                                    .foregroundStyle(.primary)
                                HStack(spacing: 6) {
                                    Text(DateFormat.shortDateTimeText(entry.date))
                                    if let title = entry.sessionTitle, !title.isEmpty {
                                        Text("·")
                                        Text(title)
                                            .lineLimit(1)
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "搜索历史输入")
            .onChange(of: searchText) { _, _ in
                _Concurrency.Task { await load() }
            }
            .navigationTitle("历史输入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func load() async {
        loading = true
        let filterSession = scope == .session ? sessionID : nil
        let result = await store.promptHistoryStore.filtered(
            serverID: store.server.id, sessionID: filterSession, query: searchText
        )
        await MainActor.run {
            entries = result
            loading = false
        }
    }
}
