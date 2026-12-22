import SwiftUI

/// 权限请求卡：允许一次 / 始终允许 / 拒绝。
struct RemotePermissionReply {
    var decision: RemotePermissionDecision
    var message: String?
}

struct RemotePermissionCard: View {
    let request: RemotePermissionRequest
    var isSubagent = false
    let onDecision: (RemotePermissionReply) -> Void
    var feedback: Binding<String> = .constant("")
    var onCollapse: () -> Void = {}

    @State private var showingFeedback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("需要权限", systemImage: "hand.raised.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                if isSubagent { Text("子代理").font(.caption2) }
                Spacer()
                Button("收起", action: onCollapse)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .accessibilityLabel("收起权限卡")
            }

            Text(request.action)
                .font(.callout.weight(.medium))

            if !request.resources.isEmpty {
                Text(request.resources.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            if let diff = request.diff {
                DisclosureGroup("查看 diff") {
                    Text(diff)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
                .font(.caption)
            }

            controls
            if showingFeedback { feedbackEditor }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("允许一次") { onDecision(RemotePermissionReply(decision: .once, message: nil)) }
                    .buttonStyle(.borderedProminent)
                Button("始终允许") { onDecision(RemotePermissionReply(decision: .always, message: nil)) }
                    .buttonStyle(.bordered)
                Button("拒绝", role: .destructive) {
                    onDecision(RemotePermissionReply(decision: .reject, message: nil))
                }
                .buttonStyle(.bordered)
            }
            Button("拒绝并说明…") { showingFeedback.toggle() }
                .font(.caption)
                .buttonStyle(.plain)
        }
        .font(.caption)
    }

    private var feedbackEditor: some View {
        HStack(spacing: 8) {
            TextField("说明替代方案（可选）", text: feedback)
                .textFieldStyle(.roundedBorder)
            Button("提交拒绝") {
                let text = feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                onDecision(RemotePermissionReply(decision: .reject, message: text.isEmpty ? nil : text))
            }
            .buttonStyle(.borderedProminent)
            .disabled(feedback.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .font(.caption)
    }
}

/// 表单/提问卡：按 server 返回的字段渲染，提交或取消。
struct RemoteFormCard: View {
    let form: RemoteFormRequest
    var isSubagent = false
    let answers: Binding<[String: RemoteFormValue]>
    let otherKeys: Binding<Set<String>>
    let onSubmit: ([String: RemoteFormValue]) -> Void
    let onCancel: () -> Void
    var onCollapse: () -> Void = {}

    init(
        form: RemoteFormRequest,
        isSubagent: Bool = false,
        answers: Binding<[String: RemoteFormValue]>,
        otherKeys: Binding<Set<String>>,
        onSubmit: @escaping ([String: RemoteFormValue]) -> Void,
        onCancel: @escaping () -> Void,
        onCollapse: @escaping () -> Void = {}
    ) {
        self.form = form
        self.isSubagent = isSubagent
        self.answers = answers
        self.otherKeys = otherKeys
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self.onCollapse = onCollapse
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(form.isQuestion ? "助手在问你" : "需要填写", systemImage: "questionmark.bubble.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                if isSubagent {
                    Text("子代理")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.15), in: .capsule)
                }
                Spacer()
                Button("收起", action: onCollapse)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .accessibilityLabel("收起表单")
            }

            Text(form.title)
                .font(.callout.weight(.medium))

            ForEach(form.fields) { field in
                fieldView(field)
            }

            HStack {
                Button("取消", role: .cancel, action: onCancel)
                Spacer()
                Button("提交") { onSubmit(answers.wrappedValue) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
    }

    @ViewBuilder
    private var canSubmit: Bool {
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
        VStack(alignment: .leading, spacing: 4) {
            if let title = field.title, !title.isEmpty {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.caption.weight(.medium))
                    if field.required == true {
                        Text("必填")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }
            if let description = field.description, !description.isEmpty {
                Text(description)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            switch field.type {
            case .boolean:
                Toggle("", isOn: Binding(
                    get: {
                        if case let .boolean(value) = answers.wrappedValue[field.key] { return value }
                        return false
                    },
                    set: { answers.wrappedValue[field.key] = .boolean($0) }
                ))
                .labelsHidden()

            case .number, .integer:
                TextField("数字", text: Binding(
                    get: { stringValue(field.key) },
                    set: { text in
                        if text.isEmpty { answers.wrappedValue[field.key] = nil }
                        else if let number = Double(text) { answers.wrappedValue[field.key] = .number(number) }
                    }
                ))
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)

            case .multiselect:
                if let options = field.options {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(options) { option in
                            Button {
                                toggle(option.value, for: field.key)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected(option.value, for: field.key)
                                          ? "checkmark.square.fill" : "square")
                                    Text(option.label)
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                        }
                        if field.custom == true {
                            otherField(field)
                        }
                    }
                }

            case .external:
                Text("这一步需要在电脑上完成。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

            case .string:
                if let options = field.options, field.custom == true {
                    Picker("", selection: Binding(
                        get: {
                            otherKeys.wrappedValue.contains(field.key)
                                ? "__other__"
                                : stringValue(field.key)
                        },
                        set: { value in
                            if value == "__other__" {
                                otherKeys.wrappedValue.insert(field.key)
                                answers.wrappedValue[field.key] = .selection([], otherText(field.key))
                            } else {
                                otherKeys.wrappedValue.remove(field.key)
                                answers.wrappedValue[field.key] = value.isEmpty
                                    ? nil
                                    : .selection([value], nil)
                            }
                        }
                    )) {
                        Text("选择…").tag("")
                        ForEach(options) { option in
                            Text(option.label).tag(option.value)
                        }
                        Text("其他…").tag("__other__")
                    }
                    .labelsHidden()
                    if otherKeys.wrappedValue.contains(field.key) {
                        TextField("回答", text: Binding(
                            get: { otherText(field.key) },
                            set: { answers.wrappedValue[field.key] = .selection([], $0) }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                } else if let options = field.options {
                    Picker("", selection: Binding(
                        get: { stringValue(field.key) },
                        set: { answers.wrappedValue[field.key] = $0.isEmpty ? nil : .string($0) }
                    )) {
                        Text("选择…").tag("")
                        ForEach(options) { option in
                            Text(option.label).tag(option.value)
                        }
                    }
                    .labelsHidden()
                } else {
                    TextField("回答", text: Binding(
                        get: { stringValue(field.key) },
                        set: { answers.wrappedValue[field.key] = $0.isEmpty ? nil : .string($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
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

    @ViewBuilder
    private func otherField(_ field: RemoteFormField) -> some View {
        if otherKeys.wrappedValue.contains(field.key) {
            TextField("回答", text: Binding(
                get: { otherText(field.key) },
                set: { answers.wrappedValue[field.key] = .selection(selectedIDs(field.key), $0) }
            ))
            .textFieldStyle(.roundedBorder)
        } else {
            Button("其他…") {
                otherKeys.wrappedValue.insert(field.key)
                answers.wrappedValue[field.key] = .selection(selectedIDs(field.key), "")
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.tint)
        }
    }

    private func selected(_ value: String, for key: String) -> Bool {
        if case let .selection(ids, _) = answers.wrappedValue[key] { return ids.contains(value) }
        if case let .strings(values) = answers.wrappedValue[key] { return values.contains(value) }
        return false
    }

    private func toggle(_ value: String, for key: String) {
        var values = selectedIDs(key)
        if let index = values.firstIndex(of: value) { values.remove(at: index) }
        else { values.append(value) }
        if otherKeys.wrappedValue.contains(key) {
            answers.wrappedValue[key] = .selection(values, otherText(key))
        } else if case .selection = answers.wrappedValue[key] {
            answers.wrappedValue[key] = .selection(values, nil)
        } else {
            answers.wrappedValue[key] = .strings(values)
        }
    }
}
