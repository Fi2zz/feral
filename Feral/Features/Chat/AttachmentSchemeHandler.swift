import Foundation
import UIKit
import WebKit

/// 自定义 scheme「feral-attachment」的 handler。
/// Web 侧用 `feral-attachment://<uuid>` 加载图片，这里从当前会话已发送的附件字节里取图；
/// 首次请求时压到长边 720、JPEG 0.7 并按 id 缓存（NSCache），避免把 2048px 原图塞进小图位。
@MainActor
final class AttachmentSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "feral-attachment"
    nonisolated static let maxDimension: CGFloat = 720
    nonisolated static let jpegQuality: CGFloat = 0.7

    /// 当前会话里仍在用的图片字节，按附件 id 索引。
    private var images: [UUID: Data] = [:]
    /// 缩略图缓存（按 id）。NSCache 自身线程安全，内存吃紧时会被系统回收。
    private let thumbnailCache = NSCache<NSString, NSData>()
    /// 已缓存的 id，用于在 `update` 时把失效的缓存条目清掉。
    private var cachedIDs: Set<UUID> = []

    /// 更新当前会话的图片字节，并清掉已不存在的 id 的缓存。
    func update(images: [UUID: Data]) {
        let newIDs = Set(images.keys)
        for id in cachedIDs.subtracting(newIDs) {
            thumbnailCache.removeObject(forKey: Self.key(id))
        }
        cachedIDs.subtract(newIDs)
        self.images = images
    }

    // MARK: - 纯函数

    /// 从 URL 解析附件 id。只认 `feral-attachment` scheme，
    /// 兼容 `feral-attachment://<uuid>`（host 形式）与 `feral-attachment:///<uuid>`（path 兜底）。
    nonisolated static func attachmentID(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        if let host = url.host, !host.isEmpty, let id = UUID(uuidString: host) {
            return id
        }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty else { return nil }
        return UUID(uuidString: path)
    }

    /// 把图片字节压成缩略图（长边 ≤ `maxDimension`、JPEG）。非图片字节返回 nil。
    nonisolated static func thumbnailData(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let resized = ImageLoader.downscale(image, maxDimension: maxDimension)
        return resized.jpegData(compressionQuality: jpegQuality)
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let id = Self.attachmentID(from: url),
              let data = images[id] else {
            Self.fail(urlSchemeTask)
            return
        }

        if let cached = thumbnailCache.object(forKey: Self.key(id)) {
            Self.respond(cached as Data, to: urlSchemeTask, request: urlSchemeTask.request)
            return
        }

        // 解码 + 缩放在后台队列做，回到主线程再回调 WebKit。
        DispatchQueue.global(qos: .userInitiated).async {
            let thumbnail = Self.thumbnailData(from: data)
            DispatchQueue.main.async { [weak self] in
                guard let thumbnail else {
                    Self.fail(urlSchemeTask)
                    return
                }
                self?.thumbnailCache.setObject(thumbnail as NSData, forKey: Self.key(id))
                self?.cachedIDs.insert(id)
                Self.respond(thumbnail, to: urlSchemeTask, request: urlSchemeTask.request)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // 无需额外处理。
    }

    // MARK: - 私有

    private nonisolated static func key(_ id: UUID) -> NSString {
        id.uuidString as NSString
    }

    private nonisolated static func fail(_ task: any WKURLSchemeTask) {
        task.didFailWithError(NSError(
            domain: "AttachmentSchemeHandler",
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: "图片已不可用。"]
        ))
    }

    private nonisolated static func respond(_ data: Data, to task: any WKURLSchemeTask, request: URLRequest) {
        let response = URLResponse(
            url: request.url ?? URL(fileURLWithPath: "/"),
            mimeType: "image/jpeg",
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}
