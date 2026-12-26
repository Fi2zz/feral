import SwiftUI

struct RemoteRequestCollectionState {
    var collapsed: Set<String> = []
    var answers: [String: [String: RemoteFormValue]] = [:]
    var otherKeys: [String: Set<String>] = [:]
    var skippedKeys: [String: Set<String>] = [:]
    var feedback: [String: String] = [:]

    mutating func toggle(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) }
        else { collapsed.insert(id) }
    }

    mutating func prune(validIDs: Set<String>) {
        collapsed.formIntersection(validIDs)
        answers = answers.filter { validIDs.contains($0.key) }
        otherKeys = otherKeys.filter { validIDs.contains($0.key) }
        skippedKeys = skippedKeys.filter { validIDs.contains($0.key) }
        feedback = feedback.filter { validIDs.contains($0.key) }
    }
}

struct RemotePendingRequestList: View {
    let permissions: [RemotePermissionRequest]
    let forms: [RemoteFormRequest]
    var selectedSessionID: String?
    var supportsKimiActions: Bool = false
    let onReplyPermission: (RemotePermissionRequest, RemotePermissionReply) -> Void
    var onCancelPermission: (RemotePermissionRequest) -> Void = { _ in }
    var onPlanAction: (RemotePermissionRequest, RemotePlanReviewAction) async -> Void = { _, _ in }
    var onGoalStartAction: (RemotePermissionRequest, RemoteGoalStartAction) async -> Void = { _, _ in }
    let onReplyForm: (RemoteFormRequest, [String: RemoteFormValue]) -> Void
    let onCancelForm: (RemoteFormRequest) -> Void

    @State private var state = RemoteRequestCollectionState()

    private var validIDs: Set<String> {
        Set(permissions.map(\.id) + forms.map(\.id))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(permissions) { request in permissionRow(request) }
                ForEach(forms) { form in formRow(form) }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: RemoteRequestPresentation.pendingListMaxHeight(
            screenHeight: UIScreen.main.bounds.height
        ))
        .onChange(of: validIDs) { _, ids in state.prune(validIDs: ids) }
    }

    private func subagentFlag(
        sessionID: String, sourceAgentID: String? = nil
    ) -> Bool {
        if let selectedSessionID, sessionID != selectedSessionID { return true }
        if let sourceAgentID, !sourceAgentID.isEmpty, sourceAgentID != "main" { return true }
        return KimiSubagentKey.parse(sessionID) != nil
    }

    @ViewBuilder
    private func permissionRow(_ request: RemotePermissionRequest) -> some View {
        let isSubagent = subagentFlag(
            sessionID: request.sessionID, sourceAgentID: request.sourceAgentID
        )
        if state.collapsed.contains(request.id) {
            capsule(title: request.action, icon: "hand.raised.fill") {
                state.toggle(request.id)
            }
        } else if RemoteRequestPresentation.isPlanReview(request) {
            PlanReviewCard(
                request: request,
                isSubagent: isSubagent,
                onAction: { action in await onPlanAction(request, action) },
                onCollapse: { state.toggle(request.id) }
            )
        } else if RemoteRequestPresentation.isGoalStart(request) {
            GoalStartApprovalCard(
                request: request,
                isSubagent: isSubagent,
                onAction: { action in await onGoalStartAction(request, action) },
                onCollapse: { state.toggle(request.id) }
            )
        } else {
            RemotePermissionCard(
                request: request,
                isSubagent: isSubagent,
                supportsKimiActions: supportsKimiActions,
                onDecision: { onReplyPermission(request, $0) },
                onLater: supportsKimiActions ? { onCancelPermission(request) } : nil,
                feedback: feedbackBinding(request.id),
                onCollapse: { state.toggle(request.id) }
            )
        }
    }

    @ViewBuilder
    private func formRow(_ form: RemoteFormRequest) -> some View {
        if state.collapsed.contains(form.id) {
            capsule(title: form.title, icon: "questionmark.bubble.fill") {
                state.toggle(form.id)
            }
        } else {
            RemoteFormCard(
                form: form,
                isSubagent: subagentFlag(sessionID: form.sessionID),
                answers: answersBinding(form),
                otherKeys: otherKeysBinding(form.id),
                skippedKeys: skippedKeysBinding(form.id),
                onSubmit: { onReplyForm(form, $0) },
                onCancel: { onCancelForm(form) },
                onCollapse: { state.toggle(form.id) }
            )
        }
    }

    private func capsule(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开请求：\(title)")
    }

    private func answersBinding(
        _ form: RemoteFormRequest
    ) -> Binding<[String: RemoteFormValue]> {
        Binding(
            get: { state.answers[form.id] ?? form.defaultAnswers },
            set: { state.answers[form.id] = $0 }
        )
    }

    private func otherKeysBinding(_ id: String) -> Binding<Set<String>> {
        Binding(
            get: { state.otherKeys[id] ?? [] },
            set: { state.otherKeys[id] = $0 }
        )
    }

    private func skippedKeysBinding(_ id: String) -> Binding<Set<String>> {
        Binding(
            get: { state.skippedKeys[id] ?? [] },
            set: { state.skippedKeys[id] = $0 }
        )
    }

    private func feedbackBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { state.feedback[id] ?? "" },
            set: { state.feedback[id] = $0 }
        )
    }
}
