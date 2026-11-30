import SwiftUI

/// 语音识别 Key 区：ASR 用单独一把 DeepSeek Key，与对话 Key 分开存。
struct AsrKeySection: View {
    @State private var value = ""
    @State private var saved = false
    @State private var error: String?

    var body: some View {
        Section {
            TextField("DeepSeek ASR API Key", text: $value)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()

            HStack {
                if saved, let fingerprint = AsrKeyStore.fingerprint() {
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
        } header: {
            Text("语音识别")
        } footer: {
            Text("按住麦克风说话，音频发给 DeepSeek 转写成文字。需要单独一把 DeepSeek API Key，与对话用的 Key 分开保存；Key 只进钥匙串。")
        }
        .onAppear { saved = AsrKeyStore.isSaved() }
        .alert("保存失败", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var trimmed: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        do {
            try AsrKeyStore.save(trimmed)
            value = ""
            saved = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func clear() {
        do {
            try AsrKeyStore.clear()
            saved = false
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    }
}
