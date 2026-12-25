import FeralSharedCore
import KimiKit
import QuickLook
import SwiftUI
import UIKit

private struct GitFileSelection: Identifiable {
    let id = UUID()
    let path: String
    let status: String
}

private struct GitGrepPreviewTarget: Identifiable {
    let id = UUID()
    let path: String
    let line: Int
}

enum GitAndChangesTab: String, CaseIterable, Identifiable {
    case git = "工作区 Git"
    case search = "代码搜索"

    var id: String { rawValue }
}

/// 会话级「工作区 Git」与「代码搜索」面板（Kimi `fs:git_status` / `fs:diff` / `fs:grep`）。
struct GitAndChangesSheet: View {
    let store: RemoteMonitorStore
    let sessionID: String
    let directory: String

    @Environment(\.dismiss) private var dismiss
    @State private var tab: GitAndChangesTab = .git

    // Git 状态
    @State private var gitStatus: KimiGitStatus?
    @State private var isLoadingGit = false
    @State private var gitError: String?
    @State private var isNotGitRepo = false
    @State private var selectedDiff: GitFileSelection?

    // 代码搜索
    @State private var query = ""
    @State private var useRegex = false
    @State private var caseSensitive = false
    @State private var grepResult: KimiGrepResult?
    @State private var isSearching = false
    @State private var grepError: String?
    @State private var grepEmptySearched = false
    @State private var previewTarget: GitGrepPreviewTarget?
    @FocusState private var searchFocused: Bool

    init(store: RemoteMonitorStore, sessionID: String, directory: String) {
        self.store = store
        self.sessionID = sessionID
        self.directory = directory
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(GitAndChangesTab.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityIdentifier("remote.gitChanges.tab")
                Divider()
                switch tab {
                case .git:
                    gitTab
                case .search:
                    searchTab
                }
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("代码与变更")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    CloseButton { dismiss() }
                }
                if tab == .git {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            _Concurrency.Task { await loadGit(force: true) }
                        } label: {
                            if isLoadingGit {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(isLoadingGit)
                        .accessibilityLabel("刷新 Git 状态")
                    }
                }
            }
        }
        .fullScreenCover(item: $selectedDiff) { selection in
            GitFileDiffSheet(selection: selection) {
                guard let kimi = store.diagnosticsAPI.kimiFeature else {
                    throw KimiError(message: "当前连接不支持 Git 差异。")
                }
                return try await kimi.fileGitDiff(
                    server: store.server, sessionID: sessionID,
                    path: selection.path, root: directory
                )
            }
        }
        .sheet(item: $previewTarget) { target in
            GitGrepPreviewSheet(
                store: store,
                sessionID: sessionID,
                directory: directory,
                path: target.path,
                line: target.line,
                onClose: { previewTarget = nil }
            )
        }
        .task {
            if gitStatus == nil { await loadGit() }
        }
    }

    // MARK: - 工作区 Git

    @ViewBuilder
    private var gitTab: some View {
        if isLoadingGit && gitStatus == nil && !isNotGitRepo {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取 Git 状态…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isNotGitRepo {
            ContentUnavailableView(
                "当前目录不是 Git 仓库",
                systemImage: "arrow.triangle.branch",
                description: Text("这个会话目录还没有初始化 Git；代码搜索仍可使用。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("remote.gitChanges.notRepo")
        } else if let gitStatus {
            List {
                Section {
                    gitHeader(gitStatus)
                }
                if let gitError {
                    Section {
                        Text(gitError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                let entries = RemoteGitPresentation.sortEntries(gitStatus.entries)
                Section("变更文件（\(entries.count)）") {
                    if entries.isEmpty {
                        Text("工作区没有未提交改动")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entries) { entry in
                            Button {
                                selectedDiff = GitFileSelection(
                                    path: entry.path, status: entry.status
                                )
                            } label: {
                                gitEntryRow(entry)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("查看 \(entry.path) 的差异")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(FeralTheme.chatBackground)
            .refreshable { await loadGit(force: true) }
        } else if let gitError {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text(gitError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    _Concurrency.Task { await loadGit(force: true) }
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func gitHeader(_ status: KimiGitStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.secondary)
                Text(status.branch.isEmpty ? "HEAD" : status.branch)
                    .font(.headline)
                    .lineLimit(1)
                if status.detached == true {
                    Text("游离 HEAD")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 8)
                Text("↑\(status.ahead) ↓\(status.behind)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 10) {
                Text("+\(status.additions)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .monospacedDigit()
                Text("−\(status.deletions)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
            if let pr = status.pullRequest {
                Button {
                    openPullRequest(pr)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.pull")
                        Text(
                            "#\(pr.number) \(RemoteGitPresentation.pullRequestStateLabel(pr.state))"
                        )
                        if !pr.url.isEmpty {
                            Image(systemName: "safari").font(.caption2)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "打开 Pull Request #\(pr.number) \(RemoteGitPresentation.pullRequestStateLabel(pr.state))"
                )
            } else if let error = status.pullRequestError?
                .trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                Text("PR 状态不可用：\(error)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func openPullRequest(_ pr: KimiPullRequest) {
        let raw = pr.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        UIApplication.shared.open(url)
    }

    private func gitEntryRow(_ entry: RemoteGitEntry) -> some View {
        let kind = RemoteGitPresentation.badgeKind(entry.status)
        return HStack(spacing: 8) {
            Text(RemoteGitPresentation.badgeText(entry.status))
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .foregroundStyle(color(for: kind))
                .frame(minWidth: 22)
            Text(entry.path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(kind == .conflicted ? Color.red : Color.primary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private func color(for kind: RemoteGitPresentation.BadgeKind) -> Color {
        switch kind {
        case .modified: return .orange
        case .added: return .green
        case .deleted: return .red
        case .renamed: return .purple
        case .untracked: return .blue
        case .conflicted: return .red
        case .unknown: return .secondary
        }
    }

    private func loadGit(force: Bool = false) async {
        guard !isLoadingGit else { return }
        if !force, gitStatus != nil { return }
        guard let kimi = store.diagnosticsAPI.kimiFeature else {
            gitError = "当前连接不支持 Git 状态。"
            return
        }
        isLoadingGit = true
        gitError = nil
        do {
            let status = try await kimi.gitStatus(
                server: store.server, sessionID: sessionID, root: directory
            )
            gitStatus = status
            isNotGitRepo = false
        } catch is CancellationError {
            // 取消不提示
        } catch {
            if RemoteGitPresentation.isNotGitRepo(error) {
                isNotGitRepo = true
                gitStatus = nil
                gitError = nil
            } else {
                gitError = RemoteGitPresentation.errorMessage(error)
                isNotGitRepo = false
            }
        }
        isLoadingGit = false
    }

    // MARK: - 代码搜索

    private var searchTab: some View {
        VStack(spacing: 0) {
            searchControls
            Divider()
            searchResults
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("搜索代码内容或正则…", text: $query)
                    .font(.callout)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { startSearch() }
                    .accessibilityIdentifier("remote.grep.input")
                if !query.isEmpty {
                    Button {
                        query = ""
                        grepResult = nil
                        grepError = nil
                        grepEmptySearched = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索内容")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                searchToggleChip("正则", isOn: $useRegex, id: "remote.grep.regex")
                searchToggleChip("区分大小写", isOn: $caseSensitive, id: "remote.grep.caseSensitive")
                Spacer(minLength: 8)
                Button {
                    startSearch()
                } label: {
                    if isSearching {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("搜索", systemImage: "magnifyingglass")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(
                    query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching
                )
                .accessibilityIdentifier("remote.grep.search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func searchToggleChip(
        _ title: String, isOn: Binding<Bool>, id: String
    ) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isOn.wrappedValue ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isOn.wrappedValue ? Color.accentColor : Color.secondary.opacity(0.12),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var searchResults: some View {
        if isSearching && grepResult == nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在搜索…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let grepError {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text(grepError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    startSearch()
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("remote.grep.error")
        } else if let result = grepResult {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text("已扫描 \(result.filesScanned) 个文件 · \(result.elapsedMs) ms")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        if isSearching {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .accessibilityIdentifier("remote.grep.stats")
                    if result.truncated {
                        Label(
                            "结果过多已截断，请缩小范围或加 include 条件",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("remote.grep.truncated")
                    }
                    if result.files.isEmpty {
                        ContentUnavailableView(
                            "没有匹配结果",
                            systemImage: "magnifyingglass",
                            description: Text("换个关键词，或关闭「区分大小写」再试。")
                        )
                        .padding(.top, 30)
                    } else {
                        ForEach(Array(result.files.enumerated()), id: \.offset) { _, file in
                            grepFileSection(file)
                        }
                    }
                }
                .padding(16)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.largeTitle)
                    .foregroundStyle(.tertiary)
                Text("输入内容后点搜索；支持正则与区分大小写")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func grepFileSection(_ file: KimiGrepFile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(file.path)
                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.secondary.opacity(0.08))
            ForEach(Array(file.matches.enumerated()), id: \.offset) { _, match in
                Button {
                    previewTarget = GitGrepPreviewTarget(path: file.path, line: match.line)
                } label: {
                    grepMatchRow(match)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开 \(file.path) 第 \(match.line) 行")
            }
        }
        .background(.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.secondary.opacity(0.12), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func grepMatchRow(_ match: KimiGrepMatch) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let before = match.before.last, !before.isEmpty {
                contextLine(before)
            }
            HStack(alignment: .top, spacing: 8) {
                Text("\(match.line)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(width: 34, alignment: .trailing)
                Text(match.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let after = match.after.first, !after.isEmpty {
                contextLine(after)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private func contextLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Color.clear.frame(width: 34, height: 1)
            Text(text)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func startSearch() {
        let pattern = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty, !isSearching else { return }
        guard let kimi = store.diagnosticsAPI.kimiFeature else {
            grepError = "当前连接不支持代码搜索。"
            grepResult = nil
            return
        }
        let regex = useRegex
        let sensitive = caseSensitive
        searchFocused = false
        isSearching = true
        grepError = nil
        grepResult = nil
        grepEmptySearched = false
        _Concurrency.Task {
            do {
                let result = try await kimi.grepFiles(
                    server: store.server, sessionID: sessionID,
                    pattern: pattern, regex: regex, caseSensitive: sensitive
                )
                grepResult = result
                grepEmptySearched = true
            } catch is CancellationError {
                // 取消不提示
            } catch {
                grepResult = nil
                grepError = RemoteGitPresentation.grepErrorMessage(error)
                    ?? RemoteGitPresentation.errorMessage(error)
                grepEmptySearched = true
            }
            isSearching = false
        }
    }
}

// MARK: - 文件 diff

private struct GitFileDiffSheet: View {
    let selection: GitFileSelection
    let load: () async throws -> KimiFileDiff

    @Environment(\.dismiss) private var dismiss
    @State private var lines: [KimiDiffLine] = []
    @State private var rawDiff = ""
    @State private var isTruncated = false
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(RemoteGitPresentation.badgeText(selection.status))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                        Text(selection.path)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取差异…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if let errorMessage {
                        VStack(spacing: 10) {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重试") {
                                _Concurrency.Task { await loadDiff() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .accessibilityIdentifier("remote.gitDiff.error")
                    } else if lines.isEmpty {
                        Text("没有可显示的差异")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else {
                        RemoteDiffView(lines: lines)
                            .accessibilityIdentifier("remote.gitDiff.diff")
                        if isTruncated {
                            Text("差异过大，仅显示前部分内容")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("文件差异")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    CloseButton { dismiss() }
                }
                if !lines.isEmpty, errorMessage == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            UIPasteboard.general.string = rawDiff
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .accessibilityLabel("复制差异")
                    }
                }
            }
        }
        .task(id: selection.id) {
            await loadDiff()
        }
    }

    private func loadDiff() async {
        isLoading = true
        errorMessage = nil
        do {
            let result = try await load()
            rawDiff = result.diff
            lines = KimiDiff.parseUnified(result.diff)
            isTruncated = result.truncated
        } catch is CancellationError {
            return
        } catch {
            errorMessage = RemoteGitPresentation.isNotGitRepo(error)
                ? "当前目录不是 Git 仓库"
                : RemoteGitPresentation.errorMessage(error)
        }
        isLoading = false
    }
}

// MARK: - 搜索命中文件预览（标注行号）

private struct GitGrepPreviewSheet: View {
    let store: RemoteMonitorStore
    let sessionID: String
    let directory: String
    let path: String
    let line: Int
    let onClose: () -> Void

    @State private var content: RemoteFilePreviewContent = .loading
    @State private var isTruncated = false
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()

    var body: some View {
        RemoteFilePreviewSheet(
            path: path,
            content: content,
            isTruncated: isTruncated,
            focusLine: line,
            onDownloadFull: { downloadFull() },
            onClose: {
                quickLookURL = nil
                previewTemp.cleanup()
                onClose()
            }
        )
        .task(id: path) {
            await load()
        }
        .quickLookPreview($quickLookURL)
        .onChange(of: quickLookURL) { _, url in
            if url == nil { previewTemp.cleanup() }
        }
        .onDisappear {
            if quickLookURL == nil { previewTemp.cleanup() }
        }
    }

    private func load() async {
        content = .loading
        do {
            let result = try await store.readTextFile(directory: directory, path: path)
            content = .text(result.text)
            isTruncated = result.truncated
        } catch {
            content = .failure(RemoteKimiExport.errorMessage(for: error))
        }
    }

    private func downloadFull() {
        let resolved = RemoteFileTree.resolvedReadPath(
            path, directory: directory, provider: store.server.provider
        )
        _Concurrency.Task {
            do {
                let data = try await store.readFileData(directory: directory, path: resolved)
                previewTemp.cleanup()
                let url = try previewTemp.write(data, name: (path as NSString).lastPathComponent)
                quickLookURL = url
            } catch {
                content = .failure(RemoteKimiExport.errorMessage(for: error))
            }
        }
    }
}
