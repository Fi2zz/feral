import FeralSharedCore
import KimiKit
import SwiftUI

/// 配额重置卡列表与历史（经已连接 Kimi 电脑 KAP，2.11+）。
struct QuotaResetCardsView: View {
    let server: RemoteServer
    let displayName: String
    var onQuotaRefreshed: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    private let client: KimiBridgeClient

    @State private var page: KimiQuotaResetCardsPage?
    @State private var loading = false
    @State private var errorText: String?
    @State private var busyCardID: String?
    @State private var dialog: Dialog?

    private enum Dialog: Identifiable {
        case reason(String)
        case confirm(KimiQuotaResetCard)
        case success(String)
        case error(String)

        var id: String {
            switch self {
            case let .reason(text): "reason-\(text)"
            case let .confirm(card): "confirm-\(card.id)"
            case let .success(text): "success-\(text)"
            case let .error(text): "error-\(text)"
            }
        }
    }

    init(
        server: RemoteServer,
        displayName: String,
        onQuotaRefreshed: @escaping () -> Void = {}
    ) {
        self.server = server
        self.displayName = displayName
        self.onQuotaRefreshed = onQuotaRefreshed
        self.client = KimiBridgeClient(server: server)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if loading && page == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取重置卡…").foregroundStyle(.secondary)
                        }
                    } else if let errorText {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText)
                                .font(.callout)
                                .foregroundStyle(.red)
                            Button("重试") {
                                _Concurrency.Task { await load() }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    } else if let page {
                        if page.availableCards.isEmpty {
                            Text("没有可用的额度重置卡。")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(page.availableCards) { card in
                                cardRow(card, isAvailable: true)
                            }
                        }
                    }
                } header: {
                    Text("可用重置卡")
                } footer: {
                    Text(KimiQuotaResetCardAvailability.hint(displayName: displayName))
                }

                if let page, !page.historyCards.isEmpty {
                    Section("历史记录") {
                        ForEach(page.historyCards) { card in
                            cardRow(card, isAvailable: false)
                        }
                    }
                }
            }
            .navigationTitle("额度重置卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            _Concurrency.Task { await load() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("刷新重置卡")
                    }
                }
            }
            .task { await load() }
            .alert(item: $dialog) { dialog in
                switch dialog {
                case let .reason(message):
                    return Alert(
                        title: Text("暂不可使用"),
                        message: Text(message),
                        dismissButton: .default(Text("好"))
                    )
                case let .confirm(card):
                    return Alert(
                        title: Text("使用这张额度重置卡恢复额度？"),
                        message: Text(card.cardName),
                        primaryButton: .default(Text("使用")) {
                            _Concurrency.Task { await use(card) }
                        },
                        secondaryButton: .cancel(Text("取消"))
                    )
                case let .success(message):
                    return Alert(
                        title: Text(message),
                        message: nil,
                        dismissButton: .default(Text("好"))
                    )
                case let .error(message):
                    return Alert(
                        title: Text("操作失败"),
                        message: Text(message),
                        dismissButton: .default(Text("好"))
                    )
                }
            }
        }
    }

    private func cardRow(_ card: KimiQuotaResetCard, isAvailable: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.cardName.isEmpty ? "额度重置卡" : card.cardName)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(KimiQuotaCardPresentation.statusLabel(card: card, isAvailable: isAvailable))
                    if let expiry = KimiQuotaCardPresentation.expiryText(card.expiredAt) {
                        Text(expiry)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isAvailable {
                if busyCardID == card.id {
                    ProgressView().controlSize(.small)
                } else {
                    Button("使用") {
                        _Concurrency.Task { await requestUse(card) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(busyCardID != nil)
                }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            page = try await client.quotaCards(server: server)
        } catch {
            if error is CancellationError { return }
            errorText = Self.message(error)
        }
    }

    private func requestUse(_ card: KimiQuotaResetCard) async {
        guard busyCardID == nil else { return }
        busyCardID = card.id
        defer { busyCardID = nil }
        do {
            let eligibility = try await client.quotaEligibility(server: server, cardID: card.id)
            if eligibility.usable {
                dialog = .confirm(card)
            } else {
                dialog = .reason(eligibility.reasonText)
            }
        } catch {
            if error is CancellationError { return }
            dialog = .error(Self.message(error))
        }
    }

    private func use(_ card: KimiQuotaResetCard) async {
        guard busyCardID == nil else { return }
        busyCardID = card.id
        defer { busyCardID = nil }
        do {
            let result = try await client.useQuotaCard(server: server, cardID: card.id)
            onQuotaRefreshed()
            await load()
            dialog = .success(KimiQuotaCardPresentation.useResultMessage(result))
        } catch {
            if error is CancellationError { return }
            dialog = .error(Self.message(error))
        }
    }

    private static func message(_ error: any Error) -> String {
        if let kimi = error as? KimiError, !kimi.message.isEmpty { return kimi.message }
        if let usage = error as? KimiUsageError { return usage.errorDescription ?? usage.localizedDescription }
        return error.localizedDescription
    }
}
