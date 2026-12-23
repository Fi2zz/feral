import KimiKit
import SwiftUI

/// 折叠后的 diff 行模型；`.fold` 承载被折叠的连续未更改上下文行。
nonisolated struct RemoteDiffDisplayRow: Equatable, Identifiable {
    enum Content: Equatable {
        case line(KimiDiffLine)
        case fold(id: String, hidden: [KimiDiffLine])
    }

    var id: String
    var content: Content
}

/// Diff 文本解析与上下文折叠纯逻辑（可单测；K13 turn diff 复用）。
nonisolated enum RemoteDiffFolding {
    /// 含 `@@` 视为 unified diff 走 `KimiDiff.parseUnified`，否则按 `+`/`-`/空格前缀分行。
    static func parse(text: String) -> [KimiDiffLine] {
        guard !text.isEmpty else { return [] }
        if text.contains("@@") {
            return KimiDiff.parseUnified(text)
        }
        return parsePlain(text)
    }

    /// 超过 `lineThreshold` 行且开启折叠时：连续 `.context` 超过 `contextThreshold` 行，
    /// 只保留首尾各 `edgeLines` 行，中间折叠为一行「展开 N 行未更改」。
    static func fold(
        lines: [KimiDiffLine],
        enabled: Bool = true,
        lineThreshold: Int = 40,
        contextThreshold: Int = 6,
        edgeLines: Int = 2
    ) -> [RemoteDiffDisplayRow] {
        guard enabled, lines.count > lineThreshold else {
            return lines.enumerated().map { index, line in
                RemoteDiffDisplayRow(id: "line-\(index)", content: .line(line))
            }
        }
        var rows: [RemoteDiffDisplayRow] = []
        rows.reserveCapacity(lines.count)
        var index = 0
        while index < lines.count {
            if lines[index].kind == .context {
                var end = index
                while end < lines.count, lines[end].kind == .context { end += 1 }
                let runCount = end - index
                if runCount > contextThreshold {
                    let edge = max(0, edgeLines)
                    let headEnd = min(end, index + edge)
                    for k in index..<headEnd {
                        rows.append(RemoteDiffDisplayRow(
                            id: "line-\(k)", content: .line(lines[k])
                        ))
                    }
                    let tailStart = max(headEnd, end - edge)
                    let hidden = Array(lines[headEnd..<tailStart])
                    if !hidden.isEmpty {
                        let foldID = "fold-\(index)"
                        rows.append(RemoteDiffDisplayRow(
                            id: foldID, content: .fold(id: foldID, hidden: hidden)
                        ))
                    }
                    for k in tailStart..<end {
                        rows.append(RemoteDiffDisplayRow(
                            id: "line-\(k)", content: .line(lines[k])
                        ))
                    }
                    index = end
                    continue
                }
            }
            rows.append(RemoteDiffDisplayRow(
                id: "line-\(index)", content: .line(lines[index])
            ))
            index += 1
        }
        return rows
    }

    private static func parsePlain(_ text: String) -> [KimiDiffLine] {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.isEmpty else { return [] }
        if normalized.hasSuffix("\n") { normalized.removeLast() }
        let rawLines = normalized.components(separatedBy: "\n")
        var result: [KimiDiffLine] = []
        var oldLine = 1
        var newLine = 1
        for line in rawLines {
            if line.hasPrefix("+") {
                result.append(KimiDiffLine(
                    id: result.count, kind: .add, text: String(line.dropFirst()),
                    oldLine: nil, newLine: newLine
                ))
                newLine += 1
            } else if line.hasPrefix("-") {
                result.append(KimiDiffLine(
                    id: result.count, kind: .delete, text: String(line.dropFirst()),
                    oldLine: oldLine, newLine: nil
                ))
                oldLine += 1
            } else if line.hasPrefix(" ") {
                result.append(KimiDiffLine(
                    id: result.count, kind: .context, text: String(line.dropFirst()),
                    oldLine: oldLine, newLine: newLine
                ))
                oldLine += 1
                newLine += 1
            } else {
                result.append(KimiDiffLine(
                    id: result.count, kind: .context, text: line,
                    oldLine: oldLine, newLine: newLine
                ))
                oldLine += 1
                newLine += 1
            }
        }
        return result
    }
}

/// 红绿行号 Diff 视图：审批卡与 turn diff 共用。
/// 初始化器：
/// - `init(lines: [KimiDiffLine], collapseContext: Bool = true)`
/// - `init(text: String, collapseContext: Bool = true)`（unified diff 或纯 `+`/`-` 文本）
struct RemoteDiffView: View {
    let lines: [KimiDiffLine]
    let collapseContext: Bool
    @State private var foldEnabled: Bool
    @State private var expandedFolds: Set<String> = []

    init(lines: [KimiDiffLine], collapseContext: Bool = true) {
        self.lines = lines
        self.collapseContext = collapseContext
        _foldEnabled = State(initialValue: collapseContext)
    }

    init(text: String, collapseContext: Bool = true) {
        self.init(
            lines: RemoteDiffFolding.parse(text: text),
            collapseContext: collapseContext
        )
    }

    private var rows: [RemoteDiffDisplayRow] {
        RemoteDiffFolding.fold(lines: lines, enabled: foldEnabled)
    }

    var body: some View {
        if lines.isEmpty {
            Text("没有可显示的差异")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if lines.count > 40 {
                    Toggle("折叠未更改上下文", isOn: $foldEnabled)
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 0.5)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: RemoteDiffDisplayRow) -> some View {
        switch row.content {
        case let .line(line):
            lineView(line)
        case let .fold(id, hidden):
            if expandedFolds.contains(id) {
                ForEach(Array(hidden.enumerated()), id: \.offset) { _, line in
                    lineView(line)
                }
            } else {
                Button {
                    expandedFolds.insert(id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "ellipsis")
                        Text("展开 \(hidden.count) 行未更改")
                        Spacer(minLength: 0)
                    }
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开 \(hidden.count) 行未更改")
            }
        }
    }

    private func lineView(_ line: KimiDiffLine) -> some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                Text(line.oldLine.map(String.init) ?? "")
                    .frame(width: 15, alignment: .trailing)
                Text(line.newLine.map(String.init) ?? "")
                    .frame(width: 15, alignment: .trailing)
            }
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.trailing, 4)
            .frame(width: 34, alignment: .trailing)

            Text(line.text.isEmpty ? " " : line.text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
        .background(background(for: line.kind))
    }

    private func background(for kind: KimiDiffLineKind) -> Color {
        switch kind {
        case .add: return Color.green.opacity(0.14)
        case .delete: return Color.red.opacity(0.14)
        case .context: return .clear
        case .meta: return Color.secondary.opacity(0.08)
        }
    }
}
