import SwiftUI

/// 智能搜索的 Key 区：Tavily / Exa / Brave，任填其一即可；DuckDuckGo 免 Key 兜底。
struct SearchKeySection: View {
    var onError: (String) -> Void = { _ in }

    var body: some View {
        Section {
            SearchKeyRow(title: "Exa", account: SearchKeyStore.exaKey, onError: onError)
            SearchKeyRow(title: "Parallel", account: SearchKeyStore.parallelKey, onError: onError)
        } header: {
            Text("智能搜索")
        } footer: {
            Text("保存了 DeepSeek Key 时优先用 DeepSeek 搜索，失败或没有结果再回退 Exa / Parallel。不填 Key 走免 Key，具体额度以服务端为准；Key 只存钥匙串。")
        }
    }
}

private struct SearchKeyRow: View {
    let title: String
    let account: String
    let onError: (String) -> Void

    @State private var value = ""
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 与 LLM Key 一致：普通 TextField 才能用第三方输入法和长按粘贴，
            // 明文靠 privacySensitive() 在切后台/截图时遮挡。
            TextField("\(title) API Key", text: $value)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()

            HStack {
                if saved, let fingerprint = SearchKeyStore.fingerprint(account: account) {
                    Label("已保存（尾部 \(fingerprint)）", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if saved {
                    Button("清除", role: .destructive, action: clear)
                        .font(.caption)
                }
                Button("保存", action: save)
                    .font(.caption)
                    .disabled(trimmed.isEmpty)
            }
        }
        .onAppear { saved = SearchKeyStore.isSaved(account: account) }
    }

    private var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        do {
            try SearchKeyStore.save(trimmed, account: account)
            value = ""
            saved = true
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func clear() {
        do {
            try SearchKeyStore.clear(account: account)
            saved = false
        } catch {
            onError(error.localizedDescription)
        }
    }
}
