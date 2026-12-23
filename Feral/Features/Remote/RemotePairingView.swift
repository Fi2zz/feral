import SwiftUI
import UIKit
import VisionKit

/// 添加电脑：扫码、粘贴 `opencode pair --remote` 的链接，手动填地址，或扫描 Kimi Code 二维码。
struct RemotePairingView: View {
    let onPaired: (RemoteServer) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var provider: RemoteProvider
    @State private var kimiStore = KimiDeviceStore()
    @State private var kimiLoggedIn = false
    @State private var kimiError: String?
    @State private var qrSession = KimiQRPairingSession()
    @State private var kimiConnection = KimiQRConnection()
    @State private var linkText = ""
    @State private var manualAddress = ""
    @State private var manualToken = ""
    @State private var directAddress = ""
    @State private var directToken = ""
    @State private var directConnecting = false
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
                if kimiLoggedIn {
                    if let deviceID = qrSession.takePendingAfterLogin() {
                        connectKimiScanned(deviceID: deviceID)
                    } else {
                        await kimiStore.load()
                    }
                }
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
                            handleScannedCode(code)
                        }
                        .ignoresSafeArea()
                        .navigationTitle(provider == .kimiCode ? "扫描 Kimi 二维码" : "扫描配对码")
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
                            description: Text(
                                provider == .kimiCode
                                    ? "在电脑上运行 `kimi rc` 查看二维码；也可以登录后从设备列表里选择电脑。"
                                    : "把电脑上的配对链接复制到剪贴板，再回来粘贴。"
                            )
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

    private var directKimiSection: some View {
        Section("直连服务器") {
            TextField("https://… 或带 #token= 的链接", text: $directAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onChange(of: directAddress) { _, value in
                    fillDirectToken(from: value)
                }
            SecureField("隧道 token", text: $directToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("从剪贴板粘贴") {
                if let value = UIPasteboard.general.string {
                    directAddress = value
                    fillDirectToken(from: value)
                }
            }
            .disabled(directConnecting)
            Button {
                connectDirectKimi()
            } label: {
                if directConnecting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在连接直连服务器…")
                    }
                } else {
                    Label("连接直连服务器", systemImage: "network")
                }
            }
            .disabled(directConnecting || directAddress.isEmpty || directToken.isEmpty)
        }
    }

    @ViewBuilder
    private var kimiSections: some View {
        directKimiSection
        Section {
            Text("登录 Kimi 后，可以远程控制账号下开着「远程控制」的电脑；也可以扫描电脑上 `kimi rc` 显示的二维码直接连接。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Section("Kimi 账号") {
            KimiLoginView(onChanged: handleKimiLoginChanged)
        }
        if let kimiError = kimiError ?? kimiConnection.error {
            Section {
                Text(kimiError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        if kimiLoggedIn {
            Section("电脑") {
                Button {
                    clearKimiErrors()
                    isScanning = true
                } label: {
                    Label("扫描二维码", systemImage: "qrcode.viewfinder")
                }
                .disabled(kimiConnection.isConnecting)

                if kimiConnection.isConnecting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在连接电脑…").foregroundStyle(.secondary)
                    }
                } else {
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
                }

                ForEach(kimiStore.devices) { device in
                    Button {
                        do {
                            onPaired(try device.savedServer())
                            dismiss()
                        } catch {
                            kimiError = "保存到钥匙串失败：\(error.localizedDescription)"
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
                    .disabled(!device.isOnline || kimiConnection.isConnecting)
                }

                Button("刷新设备") {
                    clearKimiErrors()
                    _Concurrency.Task { await kimiStore.load() }
                }
                .disabled(kimiConnection.isConnecting)
            }
        } else {
            Section("电脑") {
                if qrSession.pendingDeviceID != nil {
                    Text("已扫描到电脑，请先登录 Kimi；登录完成后会自动连接。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("登录 Kimi 后，这里会列出账号下的电脑；也可以先扫描电脑上 `kimi rc` 的二维码。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button {
                    clearKimiErrors()
                    isScanning = true
                } label: {
                    Label("扫描二维码", systemImage: "qrcode.viewfinder")
                }
            }
        }
    }

    private func fillDirectToken(from raw: String) {
        guard let link = KimiDirectLink(rawString: raw), let token = link.token else { return }
        directToken = token
    }

    private func connectDirectKimi() {
        clearKimiErrors()
        guard let link = KimiDirectLink(rawString: directAddress) else {
            kimiError = "直连地址无效，请填 https:// 开头的地址或带 #token= 的完整链接。"
            return
        }
        let token = directToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            kimiError = "还需要隧道 token。"
            return
        }
        let server = link.server(token: token)
        directConnecting = true
        _Concurrency.Task {
            do {
                _ = try await KimiClient(server: server).info(server: server, url: link.origin)
                try RemoteServerStore().upsert(server)
                await MainActor.run {
                    directConnecting = false
                    onPaired(server)
                    dismiss()
                }
            } catch {
                let message = (error as? RemoteError)?.message ?? error.localizedDescription
                await MainActor.run {
                    directConnecting = false
                    kimiError = message
                }
            }
        }
    }

    private func clearKimiErrors() {
        kimiError = nil
        kimiConnection.clearError()
    }

    private func handleScannedCode(_ code: String) {
        switch provider {
        case .opencode:
            linkText = code
            isScanning = false
            connectWithLink()
        case .kimiCode:
            isScanning = false
            switch qrSession.handleScan(code, loggedIn: kimiLoggedIn) {
            case .invalid:
                kimiConnection.cancel()
                kimiError = KimiRemoteQR.invalidMessage
            case let .connect(deviceID, _):
                connectKimiScanned(deviceID: deviceID)
            case .waitForLogin:
                clearKimiErrors()
            }
        }
    }

    private func connectKimiScanned(deviceID: String) {
        clearKimiErrors()
        kimiConnection.connect(
            deviceID: deviceID,
            isStillLoggedIn: { await KimiAuthStore.shared.isLoggedIn },
            resolve: { deviceID in
                try await kimiStore.connectableDevice(deviceID: deviceID)
            },
            save: { device in
                try device.savedServer()
            },
            storeFailed: {
                if case .failed = kimiStore.phase { return true }
                return false
            },
            onPaired: { server in
                onPaired(server)
                dismiss()
            }
        )
    }

    private func handleKimiLoginChanged() {
        _Concurrency.Task {
            let loggedIn = await KimiAuthStore.shared.isLoggedIn
            kimiLoggedIn = loggedIn
            if loggedIn {
                clearKimiErrors()
                if let deviceID = qrSession.takePendingAfterLogin() {
                    connectKimiScanned(deviceID: deviceID)
                } else {
                    await kimiStore.load()
                }
            } else {
                kimiConnection.cancel()
                kimiStore.reset()
                kimiError = nil
                qrSession.reset()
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
        private var didEmit = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !didEmit else { return }
            for item in addedItems {
                if case let .barcode(barcode) = item,
                   let value = barcode.payloadStringValue {
                    didEmit = true
                    onCode(value)
                    return
                }
            }
        }
    }
}
