@testable import FeralSharedVoice
import Foundation
import StreamTTSCore
import Testing
@testable import Feral

@Suite("TTS 播报状态机", .serialized)
@MainActor
struct TtsSpeakerTests {
    @Test("feed 只发完整句子，按顺序 yield 给播放器")
    func feedSentences() async {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二句")

        #expect(await eventually { factory.playbacks.first?.yielded.count == 1 })
        #expect(factory.playbacks.first?.yielded == ["第一句。"])

        speaker.feed("第一句。第二句。")

        #expect(await eventually { factory.playbacks.first?.yielded.count == 2 })
        #expect(factory.playbacks.first?.yielded == ["第一句。", "第二句。"])
        #expect(speaker.phase == .speaking)
    }

    @Test("流式读过的回合：endTurn 绑定刚提交的消息")
    func bindsCommitted() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "读过的。")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("读过的。")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["读过的。"] })

        speaker.endTurn(committed: item)

        #expect(speaker.speakingMessageID == item.id)

        speaker.toggle(item)

        #expect(playback.cancelled)
        #expect(playback.yielded == ["读过的。"])
        #expect(speaker.speakingMessageID == nil)
    }

    @Test("endTurn 补完流式阶段最后一句没有标点的尾巴")
    func flushesTrailingFragment() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "第一句。第二句")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二句")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        speaker.endTurn(committed: item)

        #expect(await eventually { playback.yielded == ["第一句。", "第二句"] })
    }

    @Test("endTurn 用落库正文补回最后一份快照丢掉的尾巴，且不重复")
    func recoversTailFromCommitted() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "第一句。第二句")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        speaker.endTurn(committed: item)

        #expect(await eventually { playback.yielded == ["第一句。", "第二句"] })
    }

    @Test("endTurn 补喂落库正文时，当场完成的带标点新句子也要送出")
    func recoversTerminatedTailFromCommitted() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "第一句。第二句。")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        speaker.endTurn(committed: item)

        #expect(await eventually { playback.yielded == ["第一句。", "第二句。"] })
    }

    @Test("空的 streamingText 快照不会重置断句器，尾巴仍能补回")
    func emptySnapshotKeepsFeederState() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "第一句。第二句")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二")
        speaker.feed("")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        speaker.endTurn(committed: item)

        #expect(await eventually { playback.yielded == ["第一句。", "第二句"] })
    }

    @Test("didSpeak 且没有提交消息：仍补完尾巴，不绑定消息")
    func flushesTailWithoutCommit() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二句")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        speaker.endTurn(committed: nil)

        #expect(await eventually { playback.yielded == ["第一句。", "第二句"] })
        #expect(speaker.speakingMessageID == nil)
        #expect(await eventually { speaker.phase == .idle })
    }

    @Test("没流式读过的回合：endTurn 补播 committed（子代理模式）")
    func speaksCommittedWhenSilent() async {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let item = TtsSpeechItem(id: UUID().uuidString, text: "整段回答。")

        speaker.beginTurn(autoPlay: true)
        speaker.endTurn(committed: item)

        #expect(speaker.speakingMessageID == item.id)
        #expect(await eventually {
            factory.playbacks.count == 1 && factory.playbacks[0].yielded == ["整段回答。"]
        })
    }

    @Test("stop 后本轮 feed 不再出声，beginTurn 恢复")
    func stopMutesTurn() async {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。")

        let first = factory.playbacks[0]
        #expect(await eventually { first.yielded == ["第一句。"] })

        speaker.stop()
        #expect(first.cancelled)

        speaker.feed("第一句。第二句。")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(first.yielded == ["第一句。"])
        #expect(factory.playbacks.count == 1)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("新句子。")

        #expect(await eventually {
            factory.playbacks.count == 2 && factory.playbacks[1].yielded == ["新句子。"]
        })
    }

    @Test("播报中开新一轮先停旧的")
    func newTurnStopsPrevious() async {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一轮。")

        let first = factory.playbacks[0]
        #expect(await eventually { first.yielded == ["第一轮。"] })

        speaker.beginTurn(autoPlay: true)
        #expect(first.cancelled)

        speaker.feed("第二轮。")

        #expect(await eventually {
            factory.playbacks.count == 2 && factory.playbacks[1].yielded == ["第二轮。"]
        })
    }

    @Test("缺 Key：不建播放器，每次启动只提示一次")
    func missingKey() {
        let factory = PlaybackFactory()
        let gate = TtsNoticeGate()
        let speaker = TtsSpeaker(hasKey: { false }, makePlayback: factory.make, noticeGate: gate)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("句子。")

        #expect(factory.playbacks.isEmpty)
        #expect(speaker.notice == .missingKey)

        speaker.clearNotice()
        speaker.presentMissingKey()
        #expect(speaker.notice == nil)

        gate.reset()
        speaker.presentMissingKey()
        #expect(speaker.notice == .missingKey)
    }

    @Test("播放失败：只影响本轮，每轮最多一条失败提示")
    func playbackFailure() async {
        let factory = PlaybackFactory()
        factory.startError = StartFailure()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("句子。")

        #expect(await eventually { speaker.notice == .failed("启动失败") })
        #expect(speaker.phase == .idle)
        #expect(factory.playbacks.first?.cancelled == true)

        speaker.clearNotice()
        speaker.feed("句子。第二句。")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(speaker.notice == nil)
        #expect(factory.playbacks.count == 1)

        factory.startError = nil
        speaker.beginTurn(autoPlay: true)
        speaker.feed("下一轮。")

        #expect(await eventually {
            factory.playbacks.count == 2 && factory.playbacks[1].yielded == ["下一轮。"]
        })
        #expect(speaker.notice == nil)
    }

    @Test("纯代码没有可播内容：不建播放器")
    func codeOnly() async {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("```swift\nlet x = 1\n```")

        try? await Task.sleep(for: .milliseconds(40))
        #expect(factory.playbacks.isEmpty)
        #expect(speaker.phase == .idle)
    }

    @Test("流式中途 provider 报错：只提示一次并停止本轮")
    func providerErrorStopsTurn() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。")

        let playback = try #require(factory.playbacks.first)
        #expect(await eventually { playback.yielded == ["第一句。"] })

        playback.deliverStreamError(StreamFailure())

        #expect(await eventually { speaker.notice == .failed("流式失败") })
        #expect(speaker.phase == .idle)
        #expect(playback.cancelled)

        // 同一轮第二次错误不再重复提示。
        speaker.clearNotice()
        playback.deliverStreamError(StreamFailure())
        try? await Task.sleep(for: .milliseconds(40))
        #expect(speaker.notice == nil)

        // 本轮已被停止，继续 feed 不再出声，也不重建播放器。
        speaker.feed("第一句。第二句。")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(playback.yielded == ["第一句。"])
        #expect(factory.playbacks.count == 1)
    }

    @Test("流式中点历史消息抢占本轮，feed 不再出声，toggle 停掉历史")
    func historyTapPreemptsStreamingTurn() async throws {
        let factory = PlaybackFactory()
        let speaker = makeSpeaker(factory: factory)
        let historyItem = TtsSpeechItem(id: UUID().uuidString, text: "历史消息。")

        speaker.beginTurn(autoPlay: true)
        speaker.feed("第一句。第二句")

        let streaming = try #require(factory.playbacks.first)
        #expect(await eventually { streaming.yielded == ["第一句。"] })

        // 点播历史消息会抢占流式回合；下一个播放器「挂起」模拟真实音频时长。
        factory.holdsOnFinish = true
        speaker.speak(historyItem)

        #expect(streaming.cancelled)
        #expect(speaker.speakingMessageID == historyItem.id)
        let history = try #require(factory.playbacks.last)
        #expect(await eventually { history.yielded == ["历史消息。"] })
        #expect(!history.cancelled)

        // 继续喂流式正文：不再出声，不取消历史播放器，也不重建流式播放器。
        speaker.feed("第一句。第二句。")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(streaming.yielded == ["第一句。"])
        #expect(factory.playbacks.count == 2)
        #expect(!history.cancelled)

        // 点喇叭停掉历史。
        speaker.toggle(historyItem)
        #expect(history.cancelled)
        #expect(speaker.speakingMessageID == nil)
    }
}

// MARK: - Test doubles

@MainActor
private final class FakePlayback: TtsPlayback {
    var startError: Error?
    /// 模拟「音频还在播」：`finish` 后挂起，直到 `cancel` 才返回。用于点播历史
    /// 消息的抢占测试，让历史播放器在 `endTurn` / 后续 `feed` 之后仍然「活跃」。
    var holdsOnFinish = false
    private(set) var started = false
    private(set) var yielded: [String] = []
    private(set) var finished = false
    private(set) var cancelled = false
    private let streamErrorHandler: (Error) -> Void
    private var finishContinuation: CheckedContinuation<Void, Never>?

    init(startError: Error? = nil, streamErrorHandler: @escaping (Error) -> Void) {
        self.startError = startError
        self.streamErrorHandler = streamErrorHandler
    }

    func start() async throws {
        if let startError { throw startError }
        started = true
    }

    func yield(text: String) {
        yielded.append(text)
    }

    func finish() async {
        finished = true
        if holdsOnFinish {
            await withCheckedContinuation { continuation in
                finishContinuation = continuation
            }
        }
    }

    func cancel() {
        cancelled = true
        finishContinuation?.resume()
        finishContinuation = nil
    }

    /// 模拟 provider 在流式中途报错（等价于 `DeepSeekTtsProvider.onError`）。
    func deliverStreamError(_ error: Error) {
        streamErrorHandler(error)
    }
}

@MainActor
private final class PlaybackFactory {
    var startError: Error?
    /// 给此后创建的播放器打上「finish 后挂起」标记，模拟真实音频播放时长。
    var holdsOnFinish = false
    private(set) var playbacks: [FakePlayback] = []

    func make(_ apiKey: String, onError: @escaping @Sendable (Error) -> Void) -> any TtsPlayback {
        let playback = FakePlayback(startError: startError, streamErrorHandler: onError)
        playback.holdsOnFinish = holdsOnFinish
        playbacks.append(playback)
        return playback
    }
}

private struct StartFailure: LocalizedError {
    var errorDescription: String? { "启动失败" }
}

private struct StreamFailure: LocalizedError {
    var errorDescription: String? { "流式失败" }
}

@MainActor
private func makeSpeaker(factory: PlaybackFactory) -> TtsSpeaker {
    TtsSpeaker(hasKey: { true }, makePlayback: factory.make, noticeGate: TtsNoticeGate())
}

@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<100 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
