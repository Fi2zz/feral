import FeralSharedCore
import SwiftUI

/// Chat 与 Computer 共用的搜索页：系统 toolbar + 结果列表，只有结果行不同。
public struct SearchPanel<Result: Identifiable, Row: View>: View {
    let placeholder: String
    let fieldIdentifier: String
    let emptyHint: String
    let noResultsHint: String
    let debounce: Duration
    let search: @MainActor (String) async -> [Result]
    let onSelect: (Result) -> Void
    @ViewBuilder let row: (Result) -> Row

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Result] = []
    @FocusState private var focused: Bool

    public init(
        placeholder: String,
        fieldIdentifier: String,
        emptyHint: String,
        noResultsHint: String,
        debounce: Duration = .zero,
        search: @escaping @MainActor (String) async -> [Result],
        onSelect: @escaping (Result) -> Void,
        @ViewBuilder row: @escaping (Result) -> Row
    ) {
        self.placeholder = placeholder
        self.fieldIdentifier = fieldIdentifier
        self.emptyHint = emptyHint
        self.noResultsHint = noResultsHint
        self.debounce = debounce
        self.search = search
        self.onSelect = onSelect
        self.row = row
    }

    public var body: some View {
        NavigationStack {
            List {
                if trimmedQuery.isEmpty {
                    hint(emptyHint)
                } else if results.isEmpty {
                    hint(noResultsHint)
                } else {
                    ForEach(results) { result in
                        Button {
                            dismiss()
                            onSelect(result)
                        } label: {
                            row(result)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(.clear)
            .task(id: query) {
                let trimmed = trimmedQuery
                guard !trimmed.isEmpty else {
                    results = []
                    return
                }
                try? await Task.sleep(for: debounce)
                guard !Task.isCancelled else { return }
                let found = await search(trimmed)
                guard !Task.isCancelled else { return }
                results = found
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    searchField
                        .frame(maxWidth: .infinity)
                }
            }
            .task {
                // 等转场结束再聚焦，避免键盘和动画一起抖。
                try? await Task.sleep(for: .milliseconds(350))
                focused = true
            }
        }
        .background(FeralTheme.chatBackground)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $query)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier(fieldIdentifier)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
