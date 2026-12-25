import FeralSharedCore
import SwiftUI
import UIKit

/// 统一图片查看器的单张图片描述：本地数据、远端 fileID（带鉴权加载）或 URL 字符串。
struct ViewerImage: Identifiable, Equatable, Sendable {
    var id: String
    var localData: Data?
    var remoteFileID: String?
    var sessionID: String?
    var urlString: String?
    var filename: String?

    init(
        id: String = UUID().uuidString,
        localData: Data? = nil,
        remoteFileID: String? = nil,
        sessionID: String? = nil,
        urlString: String? = nil,
        filename: String? = nil
    ) {
        self.id = id
        self.localData = localData
        self.remoteFileID = remoteFileID
        self.sessionID = sessionID
        self.urlString = urlString
        self.filename = filename
    }

    init(remoteImage: RemoteImage, fallbackSessionID: String? = nil) {
        self.id = remoteImage.id
        self.localData = remoteImage.data
        self.remoteFileID = remoteImage.remote?.fileID
        self.sessionID = remoteImage.remote?.sessionID ?? fallbackSessionID
        self.urlString = nil
        self.filename = remoteImage.name ?? remoteImage.remote?.name
    }

    static func from(
        remoteImages: [RemoteImage], fallbackSessionID: String? = nil
    ) -> [ViewerImage] {
        remoteImages.map { ViewerImage(remoteImage: $0, fallbackSessionID: fallbackSessionID) }
    }
}

/// 全屏黑色图片查看器：TabView 翻页 + UIScrollView 双指/双击缩放（1x–4x / 双击 2.5x）
/// + 带鉴权懒加载、失败重试 + 底部「保存 / 分享」走系统分享面板（无需相册权限）。
/// K15 等可复用：`ImageViewerSheet(images:initialIndex:onLoadImage:copyText:copyButtonTitle:)`。
struct ImageViewerSheet: View {
    let images: [ViewerImage]
    let onLoadImage: (ViewerImage) async -> Data?
    let copyText: String?
    let copyButtonTitle: String

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int
    @State private var loadedImages: [Int: UIImage]
    @State private var loadingIndexes: Set<Int> = []
    @State private var failedIndexes: Set<Int> = []
    @State private var shareItems: [Any] = []
    @State private var showsShare = false
    @State private var didCopy = false
    @State private var tempStore = PreviewTempStore()

    init(
        images: [ViewerImage],
        initialIndex: Int = 0,
        onLoadImage: @escaping (ViewerImage) async -> Data? = { _ in nil },
        copyText: String? = nil,
        copyButtonTitle: String = "复制"
    ) {
        self.images = images
        self.onLoadImage = onLoadImage
        self.copyText = copyText
        self.copyButtonTitle = copyButtonTitle
        let clamped = images.isEmpty ? 0 : min(max(0, initialIndex), images.count - 1)
        _selection = State(initialValue: clamped)
        var initial: [Int: UIImage] = [:]
        for (index, image) in images.enumerated() {
            if let data = image.localData, let uiImage = UIImage(data: data) {
                initial[index] = uiImage
            }
        }
        _loadedImages = State(initialValue: initial)
    }

    private var currentUIImage: UIImage? {
        images.indices.contains(selection) ? loadedImages[selection] : nil
    }

    private var currentImage: ViewerImage? {
        images.indices.contains(selection) ? images[selection] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if images.isEmpty {
                Text("没有可查看的图片")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                TabView(selection: $selection) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                        page(index: index, image: image)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
                .indexViewStyle(.page(backgroundDisplayMode: .interactive))
                .ignoresSafeArea()
            }
        }
        .overlay(alignment: .topTrailing) {
            CloseButton(style: .glass) {
                dismiss()
            }
            .buttonStyle(.plain)
            .padding(16)
        }
        .overlay(alignment: .bottom) {
            bottomBar
        }
        .statusBarHidden()
        .task(id: selection) {
            startLoadIfNeeded(selection)
        }
        .sheet(isPresented: $showsShare) {
            RemoteShareSheet(items: shareItems)
        }
        .onDisappear {
            tempStore.cleanup()
        }
    }

    private func page(index: Int, image: ViewerImage) -> some View {
        Group {
            if let uiImage = loadedImages[index] {
                ZoomableImageView(image: uiImage)
            } else if failedIndexes.contains(index) {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.7))
                    Text("图片加载失败")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.8))
                    Button("重试") {
                        retry(index)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            startLoadIfNeeded(index)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let filename = currentImage?.filename, !filename.isEmpty {
                Text(filename)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
            }
            HStack(spacing: 12) {
                Button {
                    shareImage()
                } label: {
                    Label("保存 / 分享", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(currentUIImage == nil)

                Button {
                    saveToFiles()
                } label: {
                    Label("存到文件", systemImage: "folder")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(currentUIImage == nil)

                if let copyText, !copyText.isEmpty {
                    Button {
                        copy(copyText)
                    } label: {
                        Label(
                            didCopy ? "已复制" : copyButtonTitle,
                            systemImage: didCopy ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("双击或双指缩放")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func startLoadIfNeeded(_ index: Int, force: Bool = false) {
        guard images.indices.contains(index) else { return }
        if !force, loadedImages[index] != nil || loadingIndexes.contains(index) { return }
        let image = images[index]
        if !force, let data = image.localData, let decoded = UIImage(data: data) {
            loadedImages[index] = decoded
            return
        }
        failedIndexes.remove(index)
        loadingIndexes.insert(index)
        _Concurrency.Task { @MainActor in
            let data = await onLoadImage(image)
            loadingIndexes.remove(index)
            if let data, let decoded = UIImage(data: data) {
                loadedImages[index] = decoded
                failedIndexes.remove(index)
            } else {
                failedIndexes.insert(index)
            }
        }
    }

    private func retry(_ index: Int) {
        failedIndexes.remove(index)
        loadingIndexes.remove(index)
        startLoadIfNeeded(index, force: true)
    }

    private func shareImage() {
        guard let uiImage = currentUIImage else { return }
        shareItems = [uiImage]
        showsShare = true
    }

    private func saveToFiles() {
        guard let uiImage = currentUIImage, images.indices.contains(selection) else { return }
        let original = images[selection]
        let data: Data?
        let filename: String
        if let local = original.localData, !local.isEmpty {
            data = local
            var name = RemoteKimiExport.safeAttachmentFilename(
                original.filename ?? "image", fallback: "image"
            )
            if (name as NSString).pathExtension.isEmpty {
                name += ".png"
            }
            filename = name
        } else {
            data = uiImage.pngData()
            var name = RemoteKimiExport.safeAttachmentFilename(
                original.filename ?? "image.png", fallback: "image.png"
            )
            let ext = (name as NSString).pathExtension
            if ext.isEmpty {
                name += ".png"
            } else if ext.lowercased() != "png" {
                name = (name as NSString).deletingPathExtension + ".png"
            }
            filename = name
        }
        guard let data else { return }
        do {
            let url = try tempStore.write(data, name: filename)
            shareItems = [url]
            showsShare = true
        } catch {
            shareItems = [uiImage]
            showsShare = true
        }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        didCopy = true
        _Concurrency.Task {
            try? await _Concurrency.Task.sleep(for: .seconds(1.2))
            didCopy = false
        }
    }
}

/// 标准 UIScrollView + UIImageView 缩放容器：双指 1x–4x，双击切换 1x / 2.5x。
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    var maximumZoomScale: CGFloat = 4
    var doubleTapScale: CGFloat = 2.5

    func makeCoordinator() -> Coordinator {
        Coordinator(doubleTapScale: doubleTapScale)
    }

    func makeUIView(context: Context) -> ZoomingScrollView {
        let scrollView = ZoomingScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = maximumZoomScale
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .black
        scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.scrollView = scrollView
        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.configure(image: image)
        return scrollView
    }

    func updateUIView(_ scrollView: ZoomingScrollView, context: Context) {
        context.coordinator.scrollView = scrollView
        if scrollView.imageView?.image !== image {
            scrollView.configure(image: image)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: ZoomingScrollView?
        let doubleTapScale: CGFloat

        init(doubleTapScale: CGFloat) {
            self.doubleTapScale = doubleTapScale
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomingScrollView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ZoomingScrollView)?.centerImage()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView = scrollView.imageView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                return
            }
            let scale = min(scrollView.maximumZoomScale, doubleTapScale)
            let point = gesture.location(in: imageView)
            let size = CGSize(
                width: scrollView.bounds.width / scale,
                height: scrollView.bounds.height / scale
            )
            let rect = CGRect(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2,
                width: size.width,
                height: size.height
            )
            scrollView.zoom(to: rect, animated: true)
        }
    }
}

/// UIScrollView 子类：处理图片适配与缩放后的居中。
final class ZoomingScrollView: UIScrollView {
    var imageView: UIImageView?
    private var lastBoundsSize: CGSize = .zero

    func configure(image: UIImage) {
        if imageView == nil {
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFit
            view.isUserInteractionEnabled = true
            addSubview(view)
            imageView = view
        } else {
            imageView?.image = image
        }
        setZoomScale(minimumZoomScale, animated: false)
        layoutImage()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            layoutImage()
        }
        centerImage()
    }

    func layoutImage() {
        guard let imageView, let image = imageView.image,
              bounds.width > 0, bounds.height > 0,
              image.size.width > 0, image.size.height > 0
        else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fitted = CGSize(
            width: image.size.width * scale,
            height: image.size.height * scale
        )
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
        contentInset = .zero
        centerImage()
    }

    func centerImage() {
        guard let imageView else { return }
        let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }
}
