import FeralSharedVoice
import FeralSharedCore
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

/// 只读子代理会话 sheet：复用远程消息流和权限/表单卡，不改变根会话选中。
struct RemoteSubagentSheet: View {
    let store: RemoteMonitorStore
    let target: RemoteSubagentTarget

    @Environment(\.dismiss) private var dismiss
    @State private var openedChild: RemoteSubagentTarget?
    @State private var previewFile: RemoteFilePreviewRequest?
    @State private var previewContent: RemoteFilePreviewContent = .loading
    @State private var previewTruncated = false
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()
    @State private var toast = ChatToastModel()
    @StateObject private var speaker = TtsSpeaker()
    @State private var followUpText = ""
    @State private var isSendingFollowUp = false

    private var supportsFollowUp: Bool {
        store.server.provider == .kimiCode
            && KimiSubagentKey.parse(target.sessionID) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcriptArea
            pendingRequests
            if supportsFollowUp {
                Divider()
                followUpBar
            }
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
            RemoteFilePreviewSheet(
                path: item.path,
                content: previewContent,
                isTruncated: previewTruncated,
                onDownloadFull: {
                    let path = item.path
                    previewFile = nil
                    _Concurrency.Task {
                        try? await _Concurrency.Task.sleep(for: .milliseconds(300))
                        await openQuickLookFile(path)
                    }
                }
            ) {
                previewFile = nil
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
        store.subagentCard(
            parentSessionID: target.parentSessionID,
            toolID: target.toolID,
            childSessionID: target.sessionID
        )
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
                        onOpenSubagent: { card in openChild(card) },
                        sessionID: KimiScope.root(target.sessionID),
                        onDownloadFile: { file in await downloadAttachment(file) },
                        loadToolMedia: { ref in
                            await store.loadMediaData(
                                sessionID: ref.sessionID, fileID: ref.fileID
                            )
                        },
                        loadRemoteImageData: { sid, fileID in
                            await store.loadMediaData(sessionID: sid, fileID: fileID)
                        },
                        resolveLinkMetadata: { url in
                            await resolveLinkMetadata(url)
                        }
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
                RemotePendingRequestList(
                    permissions: pendingPermissions,
                    forms: pendingForms,
                    selectedSessionID: target.sessionID,
                    supportsKimiActions: store.supportsKimiInteractions,
                    onReplyPermission: { request, reply in
                        _Concurrency.Task {
                            await store.replyPermission(
                                request, decision: reply.decision,
                                message: reply.message, errorScope: .subagent
                            )
                        }
                    },
                    onCancelPermission: { request in
                        _Concurrency.Task {
                            await store.replyPermissionLater(request, errorScope: .subagent)
                        }
                    },
                    onPlanAction: { request, action in
                        await store.replyKimiApprovalBody(
                            request, body: RemoteRequestPresentation.planBody(for: action),
                            errorScope: .subagent
                        )
                    },
                    onGoalStartAction: { request, action in
                        await store.replyKimiApprovalBody(
                            request, body: RemoteRequestPresentation.goalStartBody(for: action),
                            errorScope: .subagent
                        )
                    },
                    onReplyForm: { form, answer in
                        _Concurrency.Task {
                            await store.replyForm(form, answer: answer, errorScope: .subagent)
                        }
                    },
                    onCancelForm: { form in
                        _Concurrency.Task {
                            await store.cancelForm(form, errorScope: .subagent)
                        }
                    }
                )
                .id(target.sessionID)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var followUpBar: some View {
        let disabled = isUnavailable || isSendingFollowUp
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(
                isUnavailable ? "该子代理已结束或不存在" : "给该子代理补充指令…",
                text: $followUpText,
                axis: .vertical
            )
            .lineLimit(1...4)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            .disabled(disabled)
            .accessibilityIdentifier("remote.subagentFollowUp.input")

            Button {
                sendFollowUp()
            } label: {
                Group {
                    if isSendingFollowUp {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Circle())
            .disabled(
                disabled
                    || followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            .accessibilityLabel("发送补充指令")
            .accessibilityIdentifier("remote.subagentFollowUp.send")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(FeralTheme.chatBackground)
    }

    private func sendFollowUp() {
        let text = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSendingFollowUp else { return }
        isSendingFollowUp = true
        _Concurrency.Task {
            let error = await store.promptSubagentFollowUp(
                sessionID: target.sessionID, text: text
            )
            isSendingFollowUp = false
            if let error {
                toast.show(error)
            } else {
                followUpText = ""
            }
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

    private func resolveLinkMetadata(_ url: URL) async -> RemoteLinkMetadata? {
        guard let kimi = store.diagnosticsAPI.kimiFeature else { return nil }
        let server = store.server
        let gates = store.kimiGates
        // 元数据还没加载（版本未知）时不要写负缓存；已知 <2.11 才由 cache 记 unsupported。
        guard gates.serverVersion != nil else { return nil }
        let canUseMetadata = gates.canUseURLMetadata
        return await UrlTitleCache.shared.resolve(
            serverID: server.id,
            url: url.absoluteString,
            canUseMetadata: canUseMetadata
        ) { raw in
            let result = try await kimi.urlMetadata(server: server, url: raw)
            return (title: result.title, siteName: result.siteName)
        }
    }

    private func downloadAttachment(_ file: RemoteFileReference) async {
        guard let fileID = file.fileID, !fileID.isEmpty else {
            if !file.path.isEmpty { openFile(file.path) }
            return
        }
        let trimmedName = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = trimmedName.isEmpty
            ? (file.path as NSString).lastPathComponent
            : file.name
        let name = RemoteKimiExport.safeAttachmentFilename(rawName)
        let rootID = KimiScope.root(target.sessionID)
        do {
            let data = try await store.downloadRemoteFile(
                fileID: fileID, sessionID: rootID
            )
            previewTemp.cleanup()
            let url = try previewTemp.write(data, name: name)
            quickLookURL = url
        } catch {
            toast.show(RemoteKimiExport.attachmentErrorMessage(error))
        }
    }

    private func openFile(_ file: String) {
        if RemoteFileTree.isText(path: file) {
            previewFile = RemoteFilePreviewRequest(path: file)
            previewContent = .loading
            previewTruncated = false
            _Concurrency.Task {
                do {
                    let result = try await store.readTextFile(
                        directory: directory, path: file
                    )
                    previewContent = .text(result.text)
                    previewTruncated = result.truncated
                } catch {
                    previewContent = .failure(Self.message(error))
                    previewTruncated = false
                }
            }
            return
        }
        _Concurrency.Task {
            await openQuickLookFile(file)
        }
    }

    private func openQuickLookFile(_ file: String) async {
        do {
            let data = try await store.readFileData(directory: directory, path: file)
            previewTemp.cleanup()
            let url = try previewTemp.write(
                data, name: RemoteKimiExport.safeAttachmentFilename(
                    (file as NSString).lastPathComponent
                )
            )
            quickLookURL = url
        } catch {
            toast.show(RemoteKimiExport.attachmentErrorMessage(error))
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
