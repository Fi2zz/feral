import SwiftUI

/// 权限请求卡：允许一次 / 始终允许 / 拒绝。
struct RemotePermissionReply {
    var decision: RemotePermissionDecision
    var message: String?
}

struct RemotePermissionCard: View {
    let request: RemotePermissionRequest
    var isSubagent = false
    var supportsKimiActions = false
    let onDecision: (RemotePermissionReply) -> Void
    var onLater: (() -> Void)? = nil
    var feedback: Binding<String> = .constant("")
    var onCollapse: () -> Void = {}

    @State private var showingRejectFeedback = false
    @State private var showingAllowNote = false
    @State private var commandExpanded = false
    @State private var showingWriteContent = false
    @State private var writeDiffExpanded = false

    private var showsSubagentBadge: Bool {
        isSubagent || RemoteRequestPresentation.isSubagentRequest(request)
    }

    /// Plan 与 goal_start `reviewable: 'never'`：即使调用方误传 supportsSessionScope 也绝不渲染「始终允许」。
    private var canAlwaysAllow: Bool {
        request.supportsSessionScope
            && !RemoteRequestPresentation.isPlanReview(request)
            && !RemoteRequestPresentation.isGoalStart(request)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            Text(request.action)
                .font(.callout.weight(.medium))
                .textSelection(.enabled)

            if let riskText {
                Label(riskText, systemImage: "exclamationmark.shield.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 8))
            }

            if !request.dangerWarnings.isEmpty {
                Text("⚠️ 危险命令：" + request.dangerWarnings.joined(separator: "、"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: .rect(cornerRadius: 8))
            }

            if let command = RemoteRequestPresentation.commandText(for: request) {
                commandBlock(command)
            } else {
                let resources = RemoteRequestPresentation.detailResources(for: request)
                if !resources.isEmpty {
                    Text(resources.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }

            if let cwd = trimmed(request.commandCWD) {
                Text("目录：\(cwd)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            writePreviewSection
            diffSection

            if let expiresAt = request.expiresAt {
                Text("有效至 \(expiresAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            controls
            if showingRejectFeedback { rejectFeedbackEditor }
            if showingAllowNote { allowNoteEditor }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .sheet(isPresented: $showingWriteContent) {
            if let content = request.writeContent {
                WriteContentSheet(content: content) {
                    showingWriteContent = false
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Label("需要权限", systemImage: "hand.raised.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            if showsSubagentBadge {
                Label("子代理请求", systemImage: "person.2")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.15), in: .capsule)
            }
            Spacer()
            Button("收起", action: onCollapse)
                .buttonStyle(.plain)
                .font(.caption)
                .accessibilityLabel("收起权限卡")
        }
    }

    private var riskText: String? {
        var parts: [String] = []
        if let risk = RemoteRequestPresentation.riskLabel(request.approvalRisk) {
            parts.append("风险：\(risk)")
        }
        if let reason = trimmed(request.approvalReason) {
            parts.append(reason)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func commandBlock(_ command: String) -> some View {
        let lineCount = command.split(separator: "\n", omittingEmptySubsequences: false).count
        let isLong = lineCount > 8 || command.count > 400
        return VStack(alignment: .leading, spacing: 4) {
            Text(command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(commandExpanded ? nil : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
            if isLong {
                Button(commandExpanded ? "收起" : "展开全部") {
                    commandExpanded.toggle()
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        }
    }

    @ViewBuilder
    private var writePreviewSection: some View {
        if let content = request.writeContent {
            VStack(alignment: .leading, spacing: 4) {
                Text("将写入以下内容（\(content.count) 字符）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(content.isEmpty ? "（空文件）" : content)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 180)
                .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
                Button {
                    showingWriteContent = true
                } label: {
                    Label("查看全部", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        }
    }

    @ViewBuilder
    private var diffSection: some View {
        if let diff = request.diff, !diff.isEmpty {
            if request.writeContent != nil {
                DisclosureGroup("查看红绿 diff", isExpanded: $writeDiffExpanded) {
                    RemoteDiffView(text: diff)
                }
                .font(.caption)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("差异预览")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    RemoteDiffView(text: diff)
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("允许一次") {
                    onDecision(RemotePermissionReply(decision: .once, message: nil))
                }
                .buttonStyle(.borderedProminent)
                if canAlwaysAllow {
                    Button("始终允许") {
                        onDecision(RemotePermissionReply(decision: .always, message: nil))
                    }
                    .buttonStyle(.bordered)
                }
                Button("拒绝", role: .destructive) {
                    onDecision(RemotePermissionReply(decision: .reject, message: nil))
                }
                .buttonStyle(.bordered)
            }
            .font(.caption)

            HStack(spacing: 12) {
                if supportsKimiActions {
                    Button("允许时附言…") {
                        showingAllowNote.toggle()
                        if showingAllowNote { showingRejectFeedback = false }
                    }
                    .accessibilityLabel("允许时附言")
                }
                Button("拒绝并说明…") {
                    showingRejectFeedback.toggle()
                    if showingRejectFeedback { showingAllowNote = false }
                }
                if supportsKimiActions {
                    Button("稍后决定") { onLater?() }
                        .accessibilityHint("暂不决定，不中断当前任务")
                }
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
    }

    private var rejectFeedbackEditor: some View {
        HStack(spacing: 8) {
            TextField("说明原因或替代方案", text: feedback)
                .textFieldStyle(.roundedBorder)
            Button("发送拒绝说明") {
                let text = feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                onDecision(RemotePermissionReply(decision: .reject, message: text.isEmpty ? nil : text))
            }
            .buttonStyle(.borderedProminent)
            .disabled(feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .font(.caption)
    }

    private var allowNoteEditor: some View {
        HStack(spacing: 8) {
            TextField("附言（可选）", text: feedback)
                .textFieldStyle(.roundedBorder)
            Button("附言并允许") {
                let text = feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                onDecision(RemotePermissionReply(decision: .once, message: text.isEmpty ? nil : text))
            }
            .buttonStyle(.borderedProminent)
            .disabled(feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .font(.caption)
    }

    private func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

private struct WriteContentSheet: View {
    let content: String
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(content)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("将写入的内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onClose)
                }
            }
        }
    }
}

/// 表单/提问卡：按 server 返回的字段渲染，提交或取消。
struct RemoteFormCard: View {
    let form: RemoteFormRequest
    var isSubagent = false
    let answers: Binding<[String: RemoteFormValue]>
    let otherKeys: Binding<Set<String>>
    var skippedKeys: Binding<Set<String>> = .constant([])
    let onSubmit: ([String: RemoteFormValue]) -> Void
    let onCancel: () -> Void
    var onCollapse: () -> Void = {}

    init(
        form: RemoteFormRequest,
        isSubagent: Bool = false,
        answers: Binding<[String: RemoteFormValue]>,
        otherKeys: Binding<Set<String>>,
        skippedKeys: Binding<Set<String>> = .constant([]),
        onSubmit: @escaping ([String: RemoteFormValue]) -> Void,
        onCancel: @escaping () -> Void,
        onCollapse: @escaping () -> Void = {}
    ) {
        self.form = form
        self.isSubagent = isSubagent
        self.answers = answers
        self.otherKeys = otherKeys
        self.skippedKeys = skippedKeys
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self.onCollapse = onCollapse
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(
                    form.isQuestion ? "助手在问你" : "需要填写",
                    systemImage: "questionmark.bubble.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
                if isSubagent {
                    Label("子代理", systemImage: "person.2")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.15), in: .capsule)
                }
                Spacer()
                Button("收起", action: onCollapse)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .accessibilityLabel("收起表单")
            }

            if RemoteRequestPresentation.showsFormTitle(form) {
                Text(form.title)
                    .font(.callout.weight(.semibold))
            }

            ForEach(form.fields) { field in
                fieldView(field)
            }

            HStack {
                Button(form.isQuestion ? "取消提问" : "取消", role: .cancel, action: onCancel)
                Spacer()
                Button("提交") {
                    let submitted = RemoteRequestPresentation.formSubmissionAnswers(
                        form: form,
                        answers: answers.wrappedValue,
                        skippedKeys: skippedKeys.wrappedValue
                    )
                    onSubmit(submitted)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }

    private var canSubmit: Bool {
        if form.isQuestion {
            return RemoteRequestPresentation.canSubmitQuestion(
                form: form,
                answers: answers.wrappedValue,
                skippedKeys: skippedKeys.wrappedValue
            )
        }
        return legacyCanSubmit
    }

    /// OpenCode 表单保持原有必填校验语义。
    private var legacyCanSubmit: Bool {
        form.fields.allSatisfy { field in
            guard field.required == true else { return true }
            switch field.type {
            case .string, .multiselect:
                if let value = answers.wrappedValue[field.key] {
                    switch value {
                    case let .string(text):
                        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    case let .strings(values):
                        return !values.isEmpty
                    case let .selection(ids, other):
                        return !ids.isEmpty
                            || !(other ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    default:
                        return true
                    }
                }
                return false
            case .number, .integer, .boolean, .external:
                return answers.wrappedValue[field.key] != nil
            }
        }
    }

    private func fieldView(_ field: RemoteFormField) -> some View {
        let skipped = form.isQuestion && skippedKeys.wrappedValue.contains(field.key)
        return VStack(alignment: .leading, spacing: 6) {
            if let title = field.title, !title.isEmpty {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if RemoteRequestPresentation.showsRequiredBadge(form: form, field: field) {
                        Text("必填")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    if skipped {
                        Text("已跳过")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let description = field.description, !description.isEmpty {
                Text(description)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            fieldInput(field)

            if form.isQuestion {
                Button(skipped ? "已跳过此题 · 点此恢复" : "跳过此题") {
                    toggleSkipped(field.key)
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(skipped ? Color.secondary : Color.accentColor)
                .accessibilityLabel(skipped ? "恢复此题" : "跳过此题")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.secondary.opacity(skipped ? 0.04 : 0.07),
            in: .rect(cornerRadius: 10)
        )
        .opacity(skipped ? 0.72 : 1)
    }

    @ViewBuilder
    private func fieldInput(_ field: RemoteFormField) -> some View {
        switch field.type {
        case .boolean:
            Toggle("", isOn: Binding(
                get: {
                    if case let .boolean(value) = answers.wrappedValue[field.key] { return value }
                    return false
                },
                set: { setAnswer(.boolean($0), for: field.key) }
            ))
            .labelsHidden()

        case .number, .integer:
            TextField("数字", text: Binding(
                get: { stringValue(field.key) },
                set: { text in
                    if text.isEmpty { setAnswer(nil, for: field.key) }
                    else if let number = Double(text) { setAnswer(.number(number), for: field.key) }
                }
            ))
            .keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder)

        case .multiselect:
            if let options = field.options {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options) { option in
                        optionRow(
                            option: option,
                            selected: selected(option.value, for: field.key),
                            multi: true
                        ) {
                            toggle(option.value, for: field.key)
                        }
                    }
                    if field.custom == true {
                        multiOtherRow(field)
                    }
                }
            }

        case .external:
            Text("这一步需要在电脑上完成。")
                .font(.caption2)
                .foregroundStyle(.secondary)

        case .string:
            if let options = field.options {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options) { option in
                        optionRow(
                            option: option,
                            selected: singleSelected(option.value, for: field.key),
                            multi: false
                        ) {
                            selectSingle(
                                option.value, for: field.key, hasCustom: field.custom == true
                            )
                        }
                    }
                    if field.custom == true {
                        singleOtherSection(field)
                    }
                }
            } else {
                TextField("回答", text: Binding(
                    get: { stringValue(field.key) },
                    set: { text in
                        setAnswer(text.isEmpty ? nil : .string(text), for: field.key)
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func optionRow(
        option: RemoteFormOption,
        selected: Bool,
        multi: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: multi
                      ? (selected ? "checkmark.square.fill" : "square")
                      : (selected ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .font(.body)
                    .frame(width: 20, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description?.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ), !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(selected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.2),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityValue(selected ? "已选中" : "未选中")
    }

    @ViewBuilder
    private func singleOtherSection(_ field: RemoteFormField) -> some View {
        let isOther = otherKeys.wrappedValue.contains(field.key)
        let otherOption = RemoteFormOption(
            value: "__other__",
            label: RemoteRequestPresentation.otherLabel(for: field),
            description: field.otherDescription
        )
        VStack(alignment: .leading, spacing: 6) {
            optionRow(option: otherOption, selected: isOther, multi: false) {
                if !otherKeys.wrappedValue.contains(field.key) {
                    otherKeys.wrappedValue.insert(field.key)
                    setAnswer(.selection([], otherText(field.key)), for: field.key)
                }
            }
            if isOther {
                TextField("回答", text: Binding(
                    get: { otherText(field.key) },
                    set: { setAnswer(.selection([], $0), for: field.key) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    @ViewBuilder
    private func multiOtherRow(_ field: RemoteFormField) -> some View {
        let isOther = otherKeys.wrappedValue.contains(field.key)
        let otherOption = RemoteFormOption(
            value: "__other__",
            label: RemoteRequestPresentation.otherLabel(for: field),
            description: field.otherDescription
        )
        VStack(alignment: .leading, spacing: 6) {
            optionRow(option: otherOption, selected: isOther, multi: true) {
                toggleOther(field)
            }
            if isOther {
                TextField("回答", text: Binding(
                    get: { otherText(field.key) },
                    set: { setAnswer(.selection(selectedIDs(field.key), $0), for: field.key) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func stringValue(_ key: String) -> String {
        switch answers.wrappedValue[key] {
        case let .string(value): return value
        case let .number(value): return value.formatted()
        case let .selection(ids, other): return ids.first ?? other ?? ""
        default: return ""
        }
    }

    private func otherText(_ key: String) -> String {
        if case let .selection(_, other) = answers.wrappedValue[key] { return other ?? "" }
        return ""
    }

    private func selectedIDs(_ key: String) -> [String] {
        if case let .selection(ids, _) = answers.wrappedValue[key] { return ids }
        if case let .strings(ids) = answers.wrappedValue[key] { return ids }
        return []
    }

    private func selected(_ value: String, for key: String) -> Bool {
        if case let .selection(ids, _) = answers.wrappedValue[key] { return ids.contains(value) }
        if case let .strings(values) = answers.wrappedValue[key] { return values.contains(value) }
        return false
    }

    private func singleSelected(_ value: String, for key: String) -> Bool {
        if otherKeys.wrappedValue.contains(key) { return false }
        if case let .string(text) = answers.wrappedValue[key] { return text == value }
        if case let .selection(ids, _) = answers.wrappedValue[key] { return ids.contains(value) }
        return false
    }

    private func setAnswer(_ value: RemoteFormValue?, for key: String) {
        answers.wrappedValue[key] = value
        if value != nil {
            skippedKeys.wrappedValue.remove(key)
        }
    }

    private func toggleSkipped(_ key: String) {
        if skippedKeys.wrappedValue.contains(key) {
            skippedKeys.wrappedValue.remove(key)
        } else {
            skippedKeys.wrappedValue.insert(key)
        }
    }

    private func selectSingle(_ value: String, for key: String, hasCustom: Bool) {
        otherKeys.wrappedValue.remove(key)
        setAnswer(hasCustom ? .selection([value], nil) : .string(value), for: key)
    }

    private func toggle(_ value: String, for key: String) {
        var values = selectedIDs(key)
        if let index = values.firstIndex(of: value) { values.remove(at: index) }
        else { values.append(value) }
        if otherKeys.wrappedValue.contains(key) {
            setAnswer(.selection(values, otherText(key)), for: key)
        } else if case .selection = answers.wrappedValue[key] {
            setAnswer(.selection(values, nil), for: key)
        } else {
            setAnswer(.strings(values), for: key)
        }
    }

    private func toggleOther(_ field: RemoteFormField) {
        let key = field.key
        if otherKeys.wrappedValue.contains(key) {
            otherKeys.wrappedValue.remove(key)
            if case let .selection(ids, _) = answers.wrappedValue[key] {
                if ids.isEmpty {
                    answers.wrappedValue[key] = nil
                } else {
                    setAnswer(.selection(ids, nil), for: key)
                }
            }
        } else {
            otherKeys.wrappedValue.insert(key)
            if case let .strings(values) = answers.wrappedValue[key] {
                setAnswer(.selection(values, ""), for: key)
            } else {
                setAnswer(.selection(selectedIDs(key), ""), for: key)
            }
        }
    }
}
