import FeralSharedCore
import Combine
import Foundation
import StreamTTSCore

/// 一条可朗读的助手消息。`id` 对应所读的那条回答（本地消息的 UUID 或远程轮次 id），
/// 用来在气泡按钮上显示「正在播」。
public struct TtsSpeechItem: Identifiable, Equatable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// 非模态提示：缺 Key 或本轮播报失败。
public enum TtsNotice: Identifiable, Equatable {
    case missingKey
    case failed(String)

    public var id: String {
        switch self {
        case .missingKey:
            "missingKey"
        case .failed(let message):
            "failed-\(message)"
        }
    }
}

/// 控制「每次启动只提示一次缺 Key」，不把弹窗状态写进单例以外的任何地方。
@MainActor
final class TtsNoticeGate {
    static let shared = TtsNoticeGate()

    private var consumedMissingKey = false

    /// 本次启动内第一次调用返回 `true`，之后都返回 `false`。
    func consumeMissingKey() -> Bool {
        guard !consumedMissingKey else { return false }
        consumedMissingKey = true
        return true
    }

    /// 测试或重新登录后允许再次提示。
    func reset() {
        consumedMissingKey = false
    }
}

/// 播报状态机：流式朗读当前回答、点播历史消息、串行喂给同一个播放器。
///
/// 一轮对话由 `beginTurn(autoPlay:)` / `feed(_:)` / `endTurn(committed:)` 驱动。
/// `feed` 收到的是不断增长的全量正文快照，断句器只吐新完成的句子；是否出声由
/// 本轮 `autoPlay` 与 `muted` 决定。用户 `stop()` 只静音本轮，下一轮自动恢复。
@MainActor
public final class TtsSpeaker: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case speaking
    }

    @Published public private(set) var phase: Phase = .idle
    /// 正在播的回答标识；流式阶段为 nil，`endTurn` 绑定刚提交的那条。
    @Published public private(set) var speakingMessageID: String?
    @Published public var notice: TtsNotice?

    private let hasKey: () -> Bool
    private let makePlayback: (String, @escaping @Sendable (Error) -> Void) -> any TtsPlayback
    private let noticeGate: TtsNoticeGate

    /// 本轮生成期间的自动播报状态。
    private struct Turn {
        var autoPlay: Bool
        var muted = false
        var didSpeak = false
        var failureNotified = false
        var feeder = TtsSentenceFeeder()
        /// 最近一次真正喂进断句器的快照，以及它的长度。
        /// 空快照 / 回退快照直接忽略，避免把断句器重置后丢掉未完成的尾巴。
        var lastFedText = ""
        var fedLength = 0
    }

    /// 当前唯一在用的播放器及其串行送句任务。
    private final class ActiveSession {
        let playback: any TtsPlayback
        let pump: Task<Void, Never>
        let continuation: AsyncStream<String>.Continuation
        /// `true` 表示这是流式回合的播放器；点播历史消息时不改本轮 `didSpeak`。
        let countsForTurn: Bool
        var isFinishing = false

        init(
            playback: any TtsPlayback,
            pump: Task<Void, Never>,
            continuation: AsyncStream<String>.Continuation,
            countsForTurn: Bool
        ) {
            self.playback = playback
            self.pump = pump
            self.continuation = continuation
            self.countsForTurn = countsForTurn
        }
    }

    private var turn: Turn?
    private var session: ActiveSession?
    /// 每次停止 / 换播放器自增，防止旧的收尾任务把新状态改回 idle。
    private var generation = 0

    init(
        hasKey: @escaping () -> Bool = { DeepSeekKeyStore.isSaved() },
        // 默认闭包只在主线程的 `ensureSession()` 里调用；默认参数本身在
        // 非隔离上下文求值，所以显式声明它就在主 actor 上。
        makePlayback: @escaping (String, @escaping @Sendable (Error) -> Void) -> any TtsPlayback = { apiKey, onError in
            MainActor.assumeIsolated {
                StreamTtsPlayback(provider: DeepSeekTtsProvider(apiKey: apiKey, onError: onError))
            }
        },
        noticeGate: TtsNoticeGate = TtsNoticeGate.shared
    ) {
        self.hasKey = hasKey
        self.makePlayback = makePlayback
        self.noticeGate = noticeGate
    }

    public convenience init() {
        // 显式传一个标签参数，委托给带完整默认参数的内部指定初始化器，避免自递归。
        self.init(hasKey: { DeepSeekKeyStore.isSaved() })
    }

    // MARK: - Turn lifecycle

    /// 新回答开始生成。停掉上一轮未播完的内容，重置本轮静音状态。
    public func beginTurn(autoPlay: Bool) {
        cancelSession()
        phase = .idle
        speakingMessageID = nil
        turn = Turn(autoPlay: autoPlay)
    }

    /// 喂入最新正文快照；只把新完成的完整句子送进播放器。
    public func feed(_ fullText: String) {
        guard var turn else { return }

        // 回合收尾时 `streamingText` 可能被清空，或 SwiftUI 合并快照后只送来
        // 更短的一份。断句器遇到回退会重置，从而丢掉还没凑成句的尾巴，所以
        // 空快照 / 回退快照一律忽略；真正的收尾由 `endTurn` 用落库正文补。
        guard !fullText.isEmpty, fullText.count >= turn.fedLength else { return }
        turn.lastFedText = fullText
        turn.fedLength = fullText.count

        let sentences = turn.feeder.append(fullText)
        self.turn = turn

        guard !sentences.isEmpty, turn.autoPlay, !turn.muted else { return }
        guard let session = ensureSession(countsForTurn: true) else { return }
        for sentence in sentences {
            session.continuation.yield(sentence)
        }
    }

    /// 生成结束。流式读过的回答绑定刚提交的消息；没出过声的回合在这里补播。
    public func endTurn(committed: TtsSpeechItem?) {
        guard var ending = turn else { return }
        turn = nil

        if ending.didSpeak, !ending.muted {
            // 用落库正文补喂时，断句器可能当场就完成新句子；这些句子必须
            // 和 `finish()` 的尾巴一起送出，不能丢。
            var recovered: [String] = []
            if let committed {
                speakingMessageID = committed.id
                // 最后一次流式快照可能被 `streamingText` 的清空 / SwiftUI 合并
                // 吞掉。用落库正文把漏掉的尾巴补喂进同一个断句器；只在正文是
                // 已喂快照的延伸时补，正文被 trim 变短时跳过，避免断句器重置后
                // 把整段重读一遍。
                if committed.text.hasPrefix(ending.lastFedText) {
                    recovered = ending.feeder.append(committed.text)
                } else {
                    // 落库正文会去掉结尾空白；用去掉结尾空白的已喂快照做锚点，
                    // 仍能只补新字符，不重复已读部分。
                    let anchor = Self.trimmingTrailingWhitespace(ending.lastFedText)
                    if committed.text.hasPrefix(anchor) {
                        let extensionText = ending.lastFedText
                            + String(committed.text.dropFirst(anchor.count))
                        recovered = ending.feeder.append(extensionText)
                    }
                }
            }
            // 流式输入以「完整快照」喂入，最后一句可能没有句末标点；
            // 收尾时把断句器里剩下的尾巴按顺序补进同一个播放器。
            let chunks = recovered + ending.feeder.finish()
            if !chunks.isEmpty, let session {
                for sentence in chunks {
                    session.continuation.yield(sentence)
                }
            }
            finishSession()
        } else if !ending.didSpeak, ending.autoPlay, !ending.muted, let committed {
            speak(committed)
        } else {
            finishSession()
        }
    }

    // MARK: - On-demand speech

    /// 朗读一整条消息（历史消息或刚完成的回答）。空文本直接忽略。
    /// 点播抢占本轮：静音正在流式生成的那一轮，后续 `feed` 不再出声。
    public func speak(_ item: TtsSpeechItem) {
        let cleaned = TtsSpeechText.cleaned(item.text)
        guard TtsSpeechText.hasSpeakableContent(cleaned) else { return }

        var feeder = TtsSentenceFeeder()
        let chunks = feeder.append(cleaned) + feeder.finish()
        guard !chunks.isEmpty else { return }

        cancelSession()
        turn?.muted = true
        phase = .idle
        speakingMessageID = item.id

        guard let session = ensureSession(countsForTurn: false) else {
            speakingMessageID = nil
            return
        }
        for chunk in chunks {
            session.continuation.yield(chunk)
        }
        finishSession()
    }

    /// 喇叭按钮：正在播这条就停，否则停掉别的再播这条。
    public func toggle(_ item: TtsSpeechItem) {
        if speakingMessageID == item.id {
            stop()
        } else {
            speak(item)
        }
    }

    /// 停止当前播报；若本轮还在生成，剩余内容本轮不再出声。
    public func stop() {
        if turn != nil {
            turn?.muted = true
        }
        cancelSession()
        phase = .idle
        speakingMessageID = nil
    }

    // MARK: - Notice

    /// 每次启动只提示一次缺 Key。
    public func presentMissingKey() {
        guard noticeGate.consumeMissingKey() else { return }
        notice = .missingKey
    }

    public func clearNotice() {
        notice = nil
    }

    // MARK: - Playback plumbing

    /// 去掉结尾空白（换行 / 空格），用于对齐被 trim 过的落库正文。
    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let previous = text.index(before: end)
            guard text[previous].isWhitespace else { break }
            end = previous
        }
        return String(text[..<end])
    }

    /// 确保本轮有一个已启动的播放器；缺 Key 或启动失败时返回 nil。
    private func ensureSession(countsForTurn: Bool) -> ActiveSession? {
        if let session {
            if !session.isFinishing { return session }
            cancelSession()
        }

        guard hasKey() else {
            presentMissingKey()
            stop()
            return nil
        }

        let playback = makePlayback(DeepSeekKeyStore.savedKey() ?? "") { [weak self] error in
            Task { @MainActor [weak self] in
                self?.playbackFailed(error)
            }
        }
        let (stream, continuation) = AsyncStream<String>.makeStream(of: String.self)
        let pump = Task { [weak self] in
            do {
                try await playback.start()
            } catch {
                guard !Task.isCancelled else { return }
                self?.playbackFailed(error)
                return
            }

            for await text in stream {
                if Task.isCancelled { break }
                playback.yield(text: text)
                self?.didYield(countsForTurn: countsForTurn)
            }
        }

        let session = ActiveSession(
            playback: playback,
            pump: pump,
            continuation: continuation,
            countsForTurn: countsForTurn
        )
        self.session = session
        return session
    }

    private func didYield(countsForTurn: Bool) {
        phase = .speaking
        if countsForTurn {
            turn?.didSpeak = true
        }
    }

    /// 收尾：等排队句子喂完、音频自然播完再回 idle。
    private func finishSession() {
        guard let session else {
            phase = .idle
            speakingMessageID = nil
            return
        }
        guard !session.isFinishing else { return }
        session.isFinishing = true
        session.continuation.finish()

        let generation = generation
        Task { [weak self] in
            await session.pump.value
            await session.playback.finish()
            guard let self,
                  self.generation == generation,
                  self.session === session else { return }
            self.session = nil
            self.phase = .idle
            self.speakingMessageID = nil
        }
    }

    private func cancelSession() {
        guard let session else { return }
        self.session = nil
        generation += 1
        session.continuation.finish()
        session.pump.cancel()
        session.playback.cancel()
    }

    /// 启动失败只提示一次并停掉本轮，不影响聊天正文。
    private func playbackFailed(_ error: Error) {
        if turn?.failureNotified != true {
            turn?.failureNotified = true
            notice = .failed(DeepSeekVoiceErrorText.message(for: error))
        }
        stop()
    }
}
