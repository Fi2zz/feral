import Foundation

/// 逐张推进的编辑队列：当前项完成或跳过后再取下一项。
struct ImageEditorQueue<Element> {
    private var upcoming: [Element]
    private(set) var current: Element?

    init(_ elements: [Element] = []) {
        current = elements.first
        upcoming = Array(elements.dropFirst())
    }

    @discardableResult
    mutating func advance() -> Element? {
        current = upcoming.first
        if !upcoming.isEmpty { upcoming.removeFirst() }
        return current
    }
}
