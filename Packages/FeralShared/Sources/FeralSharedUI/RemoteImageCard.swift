import Foundation
import MarkdownUI
import SwiftUI
import UIKit

/// 远程图片只在用户点按后才请求，避免渲染一条回复就替模型向任意地址发请求。
enum RemoteImagePolicy {
    static func canLoad(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

@MainActor
enum RemoteImageStore {
    private static let cache = NSCache<NSURL, UIImage>()

    static func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    static func insert(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }
}

/// 块级图片：先显示域名和「轻点加载」，点了才下载。
public struct TapToLoadImageProvider: ImageProvider {
    public init() {}
    public func makeImage(url: URL?) -> some View {
        RemoteImageCard(url: url)
    }
}

/// 行内图片：预处理已把行内图片改成链接；这里兜底返回一个符号，不联网。
public struct PlaceholderInlineImageProvider: InlineImageProvider {
    public init() {}
    public func image(with url: URL, label: String) async throws -> Image {
        Image(systemName: "photo")
    }
}

struct RemoteImageCard: View {
    let url: URL?

    @State private var state: LoadState = .idle

    private enum LoadState {
        case idle
        case loading
        case loaded(UIImage)
        case failed
    }

    var body: some View {
        Group {
            if let url, RemoteImagePolicy.canLoad(url) {
                switch state {
                case .idle:
                    placeholder(for: url)
                case .loading:
                    loading
                case .loaded(let image):
                    displayed(image)
                case .failed:
                    failure(for: url)
                }
            } else {
                unsupported
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .markdownMargin(top: 0, bottom: 12)
        .task {
            // LazyVStack 回收后重建时，已经加载过的图直接从缓存恢复。
            guard case .idle = state, let url,
                  let image = RemoteImageStore.image(for: url) else { return }
            state = .loaded(image)
        }
    }

    private func placeholder(for url: URL) -> some View {
        Button {
            load(url)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo")
                    .font(.callout)
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.host ?? "图片")
                        .font(.callout)
                        .lineLimit(1)
                    Text("轻点加载")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        .accessibilityHint("点按后从网络加载这张图片")
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在加载图片…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private func displayed(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: 320, alignment: .leading)
            .clipShape(.rect(cornerRadius: 10))
    }

    private func failure(for url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                load(url)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text("加载失败 · 重试")
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))

            Link("打开原链接", destination: url)
                .font(.caption2)
        }
    }

    private var unsupported: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text("不支持的图片地址")
                .font(.caption)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 10))
    }

    private func load(_ url: URL) {
        if let cached = RemoteImageStore.image(for: url) {
            state = .loaded(cached)
            return
        }
        state = .loading
        _Concurrency.Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard
                    let http = response as? HTTPURLResponse,
                    (200..<300).contains(http.statusCode),
                    let image = UIImage(data: data)
                else {
                    throw URLError(.badServerResponse)
                }
                RemoteImageStore.insert(image, for: url)
                state = .loaded(image)
            } catch {
                state = .failed
            }
        }
    }
}
