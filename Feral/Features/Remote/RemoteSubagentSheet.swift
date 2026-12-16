import QuickLook
import SwiftUI
import UIKit

/// 子代理 sheet 的定位参数：父转录里的工具调用 + 子会话 ID 与兜底元数据。
struct RemoteSubagentTarget: Identifiable, Hashable {
    let parentSessionID: String
    let toolID: String
    let sessionID: String
    let fallbackTitle: String
    let fallbackDetail: String?
    let fallbackAgent: String?
    let fallbackDirectory: String

    var id: String { "\(parentSessionID)/\(toolID)" }
}

private struct SubagentPreviewFile: Identifiable {
    let id = UUID()
    let path: String
}

/// 只读子代理会话 sheet：复用远程消息流和权限/表单卡，不改变根会话选中。
struct RemoteSubagentSheet: View {
    let store: RemoteMonitorStore
    let target: RemoteSubagentTarget

    @Environment(\.dismiss) private var dismiss
    @State private var openedChild: RemoteSubagentTarget?
    @State private var previewFile: SubagentPreviewFile?
    @State private var previewText: String?
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()
    @State private var toast = ChatToastModel()
    @StateObject private var speaker = TtsSpeaker()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcriptArea
            pendingRequests
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(FeralTheme.chatBackground)
        .chatToast(toast)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sheet(item: $openedChild) { child in
            RemoteSubagentSheet(store: store, target: child)
        }
        .sheet(item: $previewFile) { item in
            NavigationStack {
                ScrollView {
                    Text(previewText ?? "读取中…")
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(item.path)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { previewFile = nil }
                    }
                }
            }
        }
        .quickLookPreview($quickLookURL)
        .onChange(of: quickLookURL) { _, url in
            if url == nil { previewTemp.cleanup() }
        }
        .onDisappear {
            if quickLookURL == nil { previewTemp.cleanup() }
            speaker.stop()
        }
        .onAppear {
            if let error = store.subagentError {
                toast.show(error)
                store.clearSubagentError()
            }
        }
        .task(id: target.sessionID) {
            await store.openSubagent(target.sessionID)
        }
        .onChange(of: store.connectionGeneration) { _, _ in
            _Concurrency.Task { await store.reloadSubagentTranscript(target.sessionID) }
        }
        .onChange(of: store.subagentError) { _, error in
            guard let error else { return }
            toast.show(error)
            store.clearSubagentError()
        }
    }

    private var transcript: RemoteSubagentTranscript? {
        store.subagentTranscripts[target.sessionID]
    }

    private var liveCard: RemoteSubagentCardModel? {
        store.subagentCard(parentSessionID: target.parentSessionID, toolID: target.toolID)
    }

    private var title: String {
        if let childTitle = nonEmpty(store.subagentSessions[target.sessionID]?.title) {
            return childTitle
        }
        if let liveTitle = nonEmpty(liveCard?.title) {
            return liveTitle
        }
        return target.fallbackTitle
    }

    private var detail: String? {
        nonEmpty(liveCard?.detail) ?? nonEmpty(target.fallbackDetail)
    }

    private var agent: String? {
        nonEmpty(store.subagentSessions[target.sessionID]?.agent)
            ?? nonEmpty(liveCard?.agent)
            ?? nonEmpty(target.fallbackAgent)
    }

    private var phase: RemoteSubagentPhase {
        if let liveCard { return liveCard.phase }
        if isUnavailable { return .done }
        if store.activeSessionIDs.contains(target.sessionID) { return .running }
        if transcript?.error != nil { return .failed }
        if transcript?.isLoaded == true { return .done }
        return .starting
    }

    private var isUnavailable: Bool {
        transcript?.isUnavailable == true
    }

    private var isRunning: Bool {
        store.activeSessionIDs.contains(target.sessionID) && !isUnavailable
    }

    private var canStop: Bool {
        isRunning && !isUnavailable
    }

    private var messages: [RemoteMessage] {
        transcript?.messages ?? []
    }

    private var isLoading: Bool {
        transcript?.isLoading == true
    }

    private var directory: String {
        if let value = store.subagentSessions[target.sessionID]?.directory,
           !value.isEmpty {
            return value
        }
        return target.fallbackDirectory
    }

    private var pendingPermissions: [RemotePermissionRequest] {
        store.pendingPermissions.filter { $0.sessionID == target.sessionID }
    }

    private var pendingForms: [RemoteFormRequest] {
        store.pendingForms.filter { $0.sessionID == target.sessionID && !$0.isGlobal }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if canStop {
                    Button {
                        _Concurrency.Task { await store.stopSubagent(target.sessionID) }
                    } label: {
                        Label("停止子代理", systemImage: "stop.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                    .accessibilityIdentifier("remote.subagentStop")
                }
                Button("完成") { dismiss() }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("remote.subagentDone")
            }
            HStack(spacing: 6) {
                statusIcon
                Text(phase.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(phase == .waiting ? .orange : .secondary)
                if let agent, !agent.isEmpty {
                    Text("· \(agent)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if isUnavailable {
                Label("子代理会话已结束或不可用", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch phase {
        case .starting, .running:
            ProgressView()
                .controlSize(.small)
        case .waiting:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private var transcriptArea: some View {
        ScrollView {
            Group {
                if messages.isEmpty && isLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在加载子代理会话…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("正在加载子代理会话")
                } else if messages.isEmpty, let error = transcript?.error, !isUnavailable {
                    VStack(spacing: 10) {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            _Concurrency.Task {
                                await store.reloadSubagentTranscript(target.sessionID)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if messages.isEmpty && !isRunning {
                    Text(isUnavailable ? "子代理会话已结束或不可用" : "等待子代理输出…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else {
                    RemoteTranscriptView(
                        messages: messages,
                        isWorking: isRunning,
                        isLoading: isLoading,
                        speaker: speaker,
                        models: store.models,
                        onOpenFile: { file in openFile(file) },
                        onLoadImage: { messageID, imageID in
                            _Concurrency.Task {
                                await store.loadRemoteImage(
                                    sessionID: target.sessionID,
                                    messageID: messageID, imageID: imageID
                                )
                            }
                        },
                        supportsSubagentSessions: true,
                        subagentCards: { turn in
                            store.subagentCards(
                                parentSessionID: target.sessionID, tools: turn.tools
                            )
                        },
                        onOpenSubagent: { card in openChild(card) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var pendingRequests: some View {
        if !pendingPermissions.isEmpty || !pendingForms.isEmpty {
            Divider()
            VStack(spacing: 10) {
                ForEach(pendingPermissions) { request in
                    RemotePermissionCard(request: request) { decision in
                        _Concurrency.Task {
                            await store.replyPermission(
                                request, decision: decision, errorScope: .subagent
                            )
                        }
                    }
                }
                ForEach(pendingForms) { form in
                    RemoteFormCard(form: form) { answer in
                        _Concurrency.Task {
                            await store.replyForm(form, answer: answer, errorScope: .subagent)
                        }
                    } onCancel: {
                        _Concurrency.Task {
                            await store.cancelForm(form, errorScope: .subagent)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func openChild(_ card: RemoteSubagentCardModel) {
        guard let childID = card.sessionID, !childID.isEmpty else { return }
        let childDirectory = store.subagentSessions[childID]?.directory ?? directory
        openedChild = RemoteSubagentTarget(
            parentSessionID: target.sessionID,
            toolID: card.id,
            sessionID: childID,
            fallbackTitle: card.title,
            fallbackDetail: card.detail,
            fallbackAgent: card.agent,
            fallbackDirectory: childDirectory
        )
    }

    private func openFile(_ file: String) {
        if !file.hasPrefix("/"), RemoteFileTree.isText(path: file) {
            previewFile = SubagentPreviewFile(path: file)
            previewText = nil
            _Concurrency.Task {
                do {
                    previewText = try await store.readFile(directory: directory, path: file)
                } catch {
                    previewText = Self.message(error)
                }
            }
            return
        }
        _Concurrency.Task {
            do {
                let data = try await store.readFileData(directory: directory, path: file)
                previewTemp.cleanup()
                let url = try previewTemp.write(
                    data, name: (file as NSString).lastPathComponent
                )
                quickLookURL = url
            } catch {
                toast.show(Self.message(error))
            }
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未命名会话" else { return nil }
        return trimmed
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }
}
