import SwiftUI

/// 权限请求卡：允许一次 / 始终允许 / 拒绝。
struct RemotePermissionCard: View {
    let request: RemotePermissionRequest
    var isSubagent = false
    let onDecision: (RemotePermissionDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("需要权限", systemImage: "hand.raised.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                if isSubagent {
                    Text("子代理")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.15), in: .capsule)
                }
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 8))
                        .textSelection(.enabled)
                }
                .font(.caption)
            }

            HStack(spacing: 8) {
                Button("允许一次") { onDecision(.once) }
                    .buttonStyle(.borderedProminent)
                Button("始终允许") { onDecision(.always) }
                    .buttonStyle(.bordered)
                Button("拒绝", role: .destructive) { onDecision(.reject) }
                    .buttonStyle(.bordered)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
    }
}

/// 表单/提问卡：按 server 返回的字段渲染，提交或取消。
struct RemoteFormCard: View {
    let form: RemoteFormRequest
    var isSubagent = false
    let onSubmit: ([String: RemoteFormValue]) -> Void
    let onCancel: () -> Void

    @State private var answers: [String: RemoteFormValue]
    @State private var otherKeys: Set<String> = []

    init(
        form: RemoteFormRequest,
        isSubagent: Bool = false,
        onSubmit: @escaping ([String: RemoteFormValue]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.form = form
        self.isSubagent = isSubagent
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        _answers = State(initialValue: form.defaultAnswers)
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
            }

            Text(form.title)
                .font(.callout.weight(.medium))

            ForEach(form.fields) { field in
                fieldView(field)
            }

            HStack {
                Button("取消", role: .cancel, action: onCancel)
                Spacer()
                Button("提交") { onSubmit(answers) }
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
                if let value = answers[field.key] {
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
                return answers[field.key] != nil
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
                        if case let .boolean(value) = answers[field.key] { return value }
                        return false
                    },
                    set: { answers[field.key] = .boolean($0) }
                ))
                .labelsHidden()

            case .number, .integer:
                TextField("数字", text: Binding(
                    get: { stringValue(field.key) },
                    set: { text in
                        if text.isEmpty { answers[field.key] = nil }
                        else if let number = Double(text) { answers[field.key] = .number(number) }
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
                            otherKeys.contains(field.key)
                                ? "__other__"
                                : stringValue(field.key)
                        },
                        set: { value in
                            if value == "__other__" {
                                otherKeys.insert(field.key)
                                answers[field.key] = .selection([], otherText(field.key))
                            } else {
                                otherKeys.remove(field.key)
                                answers[field.key] = value.isEmpty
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
                    if otherKeys.contains(field.key) {
                        TextField("回答", text: Binding(
                            get: { otherText(field.key) },
                            set: { answers[field.key] = .selection([], $0) }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                } else if let options = field.options {
                    Picker("", selection: Binding(
                        get: { stringValue(field.key) },
                        set: { answers[field.key] = $0.isEmpty ? nil : .string($0) }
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
                        set: { answers[field.key] = $0.isEmpty ? nil : .string($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func stringValue(_ key: String) -> String {
        switch answers[key] {
        case let .string(value): return value
        case let .number(value): return value.formatted()
        case let .selection(ids, other): return ids.first ?? other ?? ""
        default: return ""
        }
    }

    private func otherText(_ key: String) -> String {
        if case let .selection(_, other) = answers[key] { return other ?? "" }
        return ""
    }

    private func selectedIDs(_ key: String) -> [String] {
        if case let .selection(ids, _) = answers[key] { return ids }
        if case let .strings(ids) = answers[key] { return ids }
        return []
    }

    @ViewBuilder
    private func otherField(_ field: RemoteFormField) -> some View {
        if otherKeys.contains(field.key) {
            TextField("回答", text: Binding(
                get: { otherText(field.key) },
                set: { answers[field.key] = .selection(selectedIDs(field.key), $0) }
            ))
            .textFieldStyle(.roundedBorder)
        } else {
            Button("其他…") {
                otherKeys.insert(field.key)
                answers[field.key] = .selection(selectedIDs(field.key), "")
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.tint)
        }
    }

    private func selected(_ value: String, for key: String) -> Bool {
        if case let .selection(ids, _) = answers[key] { return ids.contains(value) }
        if case let .strings(values) = answers[key] { return values.contains(value) }
        return false
    }

    private func toggle(_ value: String, for key: String) {
        var values = selectedIDs(key)
        if let index = values.firstIndex(of: value) { values.remove(at: index) }
        else { values.append(value) }
        if otherKeys.contains(key) {
            answers[key] = .selection(values, otherText(key))
        } else if case .selection = answers[key] {
            answers[key] = .selection(values, nil)
        } else {
            answers[key] = .strings(values)
        }
    }
}
