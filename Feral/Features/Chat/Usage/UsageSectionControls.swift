import SwiftUI

struct UsageLoadingRow: View {
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(title)
                .foregroundStyle(.secondary)
        }
    }
}

struct UsageErrorRow: View {
    let message: String
    let isRefreshing: Bool
    let retry: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
            UsageRetryButton(isRefreshing: isRefreshing, action: retry)
        }
    }
}

struct UsageRefreshButton: View {
    let isRefreshing: Bool
    let action: () async -> Void

    var body: some View {
        Button(isRefreshing ? "刷新中…" : "刷新") {
            Task { await action() }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .disabled(isRefreshing)
    }
}

struct UsageRetryButton: View {
    let isRefreshing: Bool
    let action: () async -> Void

    var body: some View {
        Button(isRefreshing ? "重试中…" : "重试") {
            Task { await action() }
        }
        .disabled(isRefreshing)
    }
}
