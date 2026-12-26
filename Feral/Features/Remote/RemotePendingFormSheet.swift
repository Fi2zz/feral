import SwiftUI

/// 提问/表单卡片的底部弹出 sheet：覆盖输入框展示，下滑或收起可最小化为胶囊。
struct RemotePendingFormSheet: View {
    let forms: [RemoteFormRequest]
    var selectedSessionID: String?
    let collection: Binding<RemoteRequestCollectionState>
    let onReplyForm: (RemoteFormRequest, [String: RemoteFormValue]) -> Void
    let onCancelForm: (RemoteFormRequest) -> Void
    let onMinimize: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(forms) { form in
                    RemoteFormCard(
                        form: form,
                        isSubagent: subagentFlag(sessionID: form.sessionID),
                        answers: answersBinding(form),
                        otherKeys: otherKeysBinding(form.id),
                        skippedKeys: skippedKeysBinding(form.id),
                        onSubmit: { onReplyForm(form, $0) },
                        onCancel: { onCancelForm(form) },
                        onCollapse: onMinimize
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: .systemGroupedBackground))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private func subagentFlag(sessionID: String) -> Bool {
        if let selectedSessionID, sessionID != selectedSessionID { return true }
        return KimiSubagentKey.parse(sessionID) != nil
    }

    private func answersBinding(
        _ form: RemoteFormRequest
    ) -> Binding<[String: RemoteFormValue]> {
        Binding(
            get: { collection.wrappedValue.answers[form.id] ?? form.defaultAnswers },
            set: { collection.wrappedValue.answers[form.id] = $0 }
        )
    }

    private func otherKeysBinding(_ id: String) -> Binding<Set<String>> {
        Binding(
            get: { collection.wrappedValue.otherKeys[id] ?? [] },
            set: { collection.wrappedValue.otherKeys[id] = $0 }
        )
    }

    private func skippedKeysBinding(_ id: String) -> Binding<Set<String>> {
        Binding(
            get: { collection.wrappedValue.skippedKeys[id] ?? [] },
            set: { collection.wrappedValue.skippedKeys[id] = $0 }
        )
    }
}
