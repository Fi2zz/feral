import SwiftUI
import UIKit
import VisionKit

/// 添加电脑：扫码、粘贴 `opencode pair --remote` 的链接，或手动填地址。
struct RemotePairingView: View {
    let onPaired: (RemoteServer) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var provider: RemoteProvider
    @State private var kimiStore = KimiDeviceStore()
    @State private var kimiLoggedIn = false
    @State private var kimiSaveError: String?
    @State private var linkText = ""
    @State private var manualAddress = ""
    @State private var manualToken = ""
    @State private var phase: Phase = .idle
    @State private var isScanning = false

    init(initialProvider: RemoteProvider = .opencode, onPaired: @escaping (RemoteServer) -> Void) {
        self.onPaired = onPaired
        _provider = State(initialValue: initialProvider)
    }

    private enum Phase: Equatable {
        case idle
        case connecting
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("类型") {
                    Picker("", selection: $provider) {
                        Text("OpenCode").tag(RemoteProvider.opencode)
                        Text("Kimi Code").tag(RemoteProvider.kimiCode)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if provider == .opencode {
                Section {
                    Text("在电脑上运行 `opencode pair --remote`，扫描它显示的二维码，或粘贴它打印的链接。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Section("配对码") {
                    TextField("粘贴配对链接", text: $linkText, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...5)

                    Button("从剪贴板粘贴") {
                        if let value = UIPasteboard.general.string {
                            linkText = value
                        }
                    }

                    Button {
                        isScanning = true
                    } label: {
                        Label("扫描二维码", systemImage: "qrcode.viewfinder")
                    }

                    Button {
                        connectWithLink()
                    } label: {
                        Label("连接", systemImage: "link")
                    }
                    .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || phase == .connecting)
                }

                Section("手动填地址") {
                    TextField("http://192.168.1.2:4096", text: $manualAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("配对 token", text: $manualToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        connectManually()
                    } label: {
                        Label("用地址连接", systemImage: "network")
                    }
                    .disabled(manualAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || phase == .connecting)
                }

                if phase == .connecting {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在连接…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if case let .failed(message) = phase {
                    Section {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                } else {
                    kimiSections
                }
            }
            .task(id: provider) {
                guard provider == .kimiCode else { return }
                kimiLoggedIn = await KimiAuthStore.shared.isLoggedIn
                if kimiLoggedIn { await kimiStore.load() }
            }
            .navigationTitle("添加电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $isScanning) {
                NavigationStack {
                    if DataScannerViewController.isSupported {
                        RemoteQRScanner { code in
                            linkText = code
                            isScanning = false
                            connectWithLink()
                        }
                        .ignoresSafeArea()
                        .navigationTitle("扫描配对码")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { isScanning = false }
                            }
                        }
                    } else {
                        ContentUnavailableView(
                            "这台设备不能扫码",
                            systemImage: "camera.fill",
                            description: Text("把电脑上的配对链接复制到剪贴板，再回来粘贴。")
                        )
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("好") { isScanning = false }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var kimiSections: some View {
        Section {
            Text("登录 Kimi 后，可以远程控制账号下开着「远程控制」的电脑。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Section("Kimi 账号") {
            KimiLoginView(onChanged: {
                _Concurrency.Task {
                    kimiLoggedIn = await KimiAuthStore.shared.isLoggedIn
                    if kimiLoggedIn {
                        await kimiStore.load()
                    } else {
                        kimiStore.reset()
                        kimiSaveError = nil
                    }
                }
            })
        }
        if kimiLoggedIn {
            Section("电脑") {
                switch kimiStore.phase {
                case .idle, .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取设备…").foregroundStyle(.secondary)
                    }
                case let .failed(message):
                    Text(message).font(.callout).foregroundStyle(.red)
                case .loaded where kimiStore.devices.isEmpty:
                    Text("没有在线设备。先在电脑上运行 `kimi rc`，并保持联网。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .loaded where !kimiStore.hasOnlineDevice:
                    Text("没有在线设备。下面这些电脑现在都离线，确认它们开着并联网。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .loaded:
                    EmptyView()
                }

                ForEach(kimiStore.devices) { device in
                    Button {
                        do {
                            onPaired(try device.savedServer())
                            dismiss()
                        } catch {
                            kimiSaveError = "保存到钥匙串失败：\(error.localizedDescription)"
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.alias)
                                Text(device.isOnline ? "在线" : "离线")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if device.isOnline {
                                Image(systemName: "checkmark.circle")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .disabled(!device.isOnline)
                }

                if let kimiSaveError {
                    Text(kimiSaveError)
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                Button("刷新设备") {
                    kimiSaveError = nil
                    _Concurrency.Task { await kimiStore.load() }
                }
            }
        } else {
            Section("电脑") {
                Text("登录 Kimi 后，这里会列出账号下的电脑。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func connectWithLink() {
        guard let link = OpenCodePairingLink.decode(linkText) else {
            phase = .failed("这不是 OpenCode 配对码。确认复制的是 `opencode pair --remote` 打印的完整链接。")
            return
        }
        guard !link.isLoopback else {
            phase = .failed("这个地址只监听本机，手机连不到。重新运行 `opencode pair --remote`。")
            return
        }
        phase = .connecting
        _Concurrency.Task {
            do {
                let server = try await RemoteClient().redeemPairing(link)
                do { try RemoteServerStore().upsert(server) }
                catch {
                    await MainActor.run { phase = .failed("配对成功，但保存到钥匙串失败：\(error.localizedDescription)") }
                    return
                }
                await MainActor.run {
                    phase = .idle
                    onPaired(server)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    phase = .failed((error as? RemoteError)?.message ?? error.localizedDescription)
                }
            }
        }
    }

    private func connectManually() {
        let address = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let origin = RemoteServer.normalizedOrigin(address) else {
            phase = .failed("地址要是 http(s):// 开头的服务器地址，例如 http://192.168.1.2:4096。")
            return
        }
        let token = manualToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            phase = .failed("还需要配对 token。它通常跟着 `opencode pair` 的链接一起给出。")
            return
        }
        let server = RemoteServer(name: URL(string: origin)?.host ?? "电脑", url: origin, token: token)
        phase = .connecting
        _Concurrency.Task {
            do {
                _ = try await RemoteClient().info(server: server, url: origin)
                do { try RemoteServerStore().upsert(server) }
                catch {
                    await MainActor.run { phase = .failed("连接成功，但保存到钥匙串失败：\(error.localizedDescription)") }
                    return
                }
                await MainActor.run {
                    phase = .idle
                    onPaired(server)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    phase = .failed((error as? RemoteError)?.message ?? error.localizedDescription)
                }
            }
        }
    }
}

/// VisionKit 二维码扫描。不支持相机的设备由上层退回粘贴。
private struct RemoteQRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for item in addedItems {
                if case let .barcode(barcode) = item,
                   let value = barcode.payloadStringValue {
                    onCode(value)
                    return
                }
            }
        }
    }
}
