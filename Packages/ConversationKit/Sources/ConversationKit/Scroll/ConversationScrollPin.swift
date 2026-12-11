//
//  ConversationScrollPin.swift
//  ConversationKit (Feral fork)
//
//  Extracted from ConversationView.swift's "Push and Pin" scroll behavior.
//  Upstream: https://github.com/peterfriese/ConversationKit
//  Licensed under the Apache License, Version 2.0.
//

import Foundation

/// 把一条消息钉在视口顶部，直到用户自己拖动。
///
/// ConversationKit 的原始行为是：发送后 `scrollTo(用户消息, anchor: .top)`，
/// 内容增长时继续钉住同一个锚点，用户一拖就停止。
/// 这里把“钉住哪一条”抽出来，滚动视图和状态模型可以共用。
public struct ConversationScrollPin: Equatable {
    public private(set) var pinnedID: AnyHashable?

    public init() {}

    public var isPinned: Bool { pinnedID != nil }

    public mutating func pin(to id: AnyHashable) {
        pinnedID = id
    }

    public mutating func unpin() {
        pinnedID = nil
    }

    public mutating func reset() {
        pinnedID = nil
    }
}
