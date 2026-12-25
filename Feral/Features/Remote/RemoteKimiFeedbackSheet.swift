import FeralSharedCore
import SwiftUI

/// 点踩补充原因 sheet：6 个默认中文原因 chips + 选填说明（≤2000 字）。
struct KimiFeedbackDetailsSheet: View {
    let onSubmit: ([String], String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedReasons: Set<String> = []
    @State private var note = ""
    @State private var submitting = false

    private var canSubmit: Bool {
        KimiFeedbackSupport.details(reasons: Array(selectedReasons), content: note) != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("哪里不满意？可多选")
                        .font(.subheadline.weight(.semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                        ForEach(KimiFeedbackSupport.defaultReasons) { reason in
                            let selected = selectedReasons.contains(reason.id)
                            Button {
                                if selected {
                                    selectedReasons.remove(reason.id)
                                } else {
                                    selectedReasons.insert(reason.id)
                                }
                            } label: {
                                Text(reason.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("补充说明（可选）")
                            .font(.subheadline.weight(.semibold))
                        TextEditor(text: $note)
                            .font(.body)
                            .frame(minHeight: 120)
                            .padding(6)
                            .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 10))
                            .accessibilityIdentifier("kimi.feedback.note")
                        Text("\(min(note.count, KimiFeedbackSupport.maxContentLength))/\(KimiFeedbackSupport.maxContentLength)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(16)
            }
            .navigationTitle("反馈详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let reasons = Array(selectedReasons)
                        let content = note
                        submitting = true
                        _Concurrency.Task {
                            await onSubmit(reasons, content)
                            await MainActor.run {
                                submitting = false
                                dismiss()
                            }
                        }
                    } label: {
                        if submitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("提交")
                        }
                    }
                    .disabled(!canSubmit || submitting)
                    .accessibilityIdentifier("kimi.feedback.submit")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
