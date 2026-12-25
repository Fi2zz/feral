import FeralSharedCore
import SwiftUI

/// DeepSeek API Key 区：语音识别、语音播报和智能搜索共用一把 Key，
/// 与对话提供商的凭据分开存。
struct DeepSeekKeySection: View {
    var onError: (String) -> Void = { _ in }

    @State private var value = ""
    @State private var saved = false

    var body: some View {
        Section {
            HStack(spacing: 10) {
                TextField("DeepSeek API Key", text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()

                if saved {
                    Button("清除", role: .destructive, action: clear)
                        .font(.caption)
                } else {
                    Button("保存", action: save)
                        .font(.caption)
                        .disabled(trimmed.isEmpty)
                }
            }
        } header: {
            Text("DeepSeek")
        } footer: {
            Text("同一把 Key 用于语音识别、语音播报和智能搜索；只存钥匙串，不进仓库。")
        }
        .onAppear { saved = DeepSeekKeyStore.isSaved() }
    }

    private var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        do {
            try DeepSeekKeyStore.save(trimmed)
            value = ""
            saved = true
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func clear() {
        do {
            try DeepSeekKeyStore.clear()
            saved = false
        } catch {
            onError(error.localizedDescription)
        }
    }
}
