import SwiftUI

/// 提问/表单卡片的底部弹出 sheet：顶部固定「收起 / 取消提问 / 提交」，内容区滚动。
struct RemotePendingFormSheet: View {
    let forms: [RemoteFormRequest]
    var selectedSessionID: String?
    let collection: Binding<RemoteRequestCollectionState>
    let onReplyForm: (RemoteFormRequest, [String: RemoteFormValue]) -> Void
    let onCancelForm: (RemoteFormRequest) -> Void
    let onMinimize: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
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
                            onCollapse: onMinimize,
                            showsCardChrome: false
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            Button("收起", action: onMinimize)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel("收起表单")
            Spacer()
            Button(cancelTitle, role: .cancel, action: cancelForms)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityIdentifier("remote.questionSheet.cancel")
            Button("提交") { submitForms() }
                .buttonStyle(.borderedProminent)
                .disabled(!submissionAllowed)
                .accessibilityIdentifier("remote.questionSheet.submit")
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var cancelTitle: String {
        forms.allSatisfy(\.isQuestion) ? "取消提问" : "取消"
    }

    private var submissionAllowed: Bool {
        RemoteRequestPresentation.formSheetSubmissionAllowed(
            forms: forms,
            answersByForm: collection.wrappedValue.answers,
            skippedKeysByForm: collection.wrappedValue.skippedKeys
        )
    }

    private func cancelForms() {
        for form in forms { onCancelForm(form) }
    }

    private func submitForms() {
        let state = collection.wrappedValue
        for form in forms {
            let submitted = RemoteRequestPresentation.formSubmissionAnswers(
                form: form,
                answers: state.answers[form.id] ?? form.defaultAnswers,
                skippedKeys: state.skippedKeys[form.id] ?? []
            )
            onReplyForm(form, submitted)
        }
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
